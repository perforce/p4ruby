# vim:ts=2:sw=2:et:
#-------------------------------------------------------------------------------
# Copyright (c) 2026, Perforce Software, Inc.  All rights reserved.
#
# Redistribution and use in source and binary forms, with or without
# modification, are permitted provided that the following conditions are met:
#
# 1.  Redistributions of source code must retain the above copyright
#     notice, this list of conditions and the following disclaimer.
#
# 2.  Redistributions in binary form must reproduce the above copyright
#     notice, this list of conditions and the following disclaimer in the
#     documentation and/or other materials provided with the distribution.
#
# THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
# "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
# LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS
# FOR A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL PERFORCE
# SOFTWARE, INC. BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
# SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
# LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
# DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON
# ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR
# TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF
# THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH
# DAMAGE.
#-------------------------------------------------------------------------------
require 'rbconfig'
require 'socket'

class TC_RpcRetries < Test::Unit::TestCase

  include P4RubyTest

  class MessageRecorder < P4::OutputHandler
    attr_reader :messages

    def initialize
      @messages = []
    end

    def outputMessage( msg )
      @messages.push( msg.to_s )
      return P4::REPORT
    end
  end

  RATE_LIMIT_SERVER_LEVEL = 63

  SLOT_HOLDER = %(p4 = P4.new; p4.port, p4.user, p4.password = ARGV; ) +
                %(p4.connect; p4.run_counters)

  def name
    "Test rpc retries"
  end

  def free_port
    socket = TCPServer.new( '127.0.0.1', 0 )
    port = socket.addr[ 1 ]
    socket.close
    return port
  end

  def start_test_server
    @p4.disconnect if @p4.connected?
    port = free_port
    options = { :out => File::NULL, :err => File::NULL }
    options[ :pgroup ] = true unless windows_test?
    pid = spawn( %(#{@@P4D} -r #{server_root} -L log -p localhost:#{port}),
                 options )
    p4 = P4.new
    p4.port = "localhost:#{port}"
    p4.password = SUPER_PASSWORD
    deadline = Time.now + 10
    begin
      p4.connect
    rescue P4Exception
      raise if Time.now > deadline
      sleep( 0.25 )
      retry
    end
    p4.run_login
    return p4, pid
  end

  def stop_test_server( pid )
    return if pid.nil?
    begin
      if windows_test?
        system( "taskkill /f /pid #{pid}", out: File::NULL, err: File::NULL )
      else
        Process.kill( 'KILL', -pid )
      end
      Process.wait( pid )
    rescue Errno::ESRCH, Errno::ECHILD, Errno::EPERM
    end
  end

  def with_test_server
    p4, pid = start_test_server
    begin
      yield p4, pid
    ensure
      begin
        p4.set_break( nil )
        p4.handler = nil
        p4.disconnect if p4.connected?
      rescue P4Exception, StandardError
      end
      stop_test_server( pid )
    end
  end

  def slow_command_trigger( p4, command, seconds )
    if windows_test?
      sleep_command = %(cmd /c cd \\ && ping -n #{seconds + 1} 127.0.0.1 > NUL)
    else
      sleep_command = "sleep #{seconds}"
    end
    triggers = p4.fetch_triggers
    triggers[ 'Triggers' ] =
      [ %(slow command pre-user-#{command} "#{sleep_command}") ]
    p4.save_triggers( triggers )
    p4.disconnect
    p4.connect
    p4.run_info
  end

  def command_starts( command )
    count = 0
    File.open( File.join( server_root, 'log' ), 'r:BINARY' ) do
      |f|
      f.each_line do
        |line|
        count += 1 if line.rstrip.end_with?( "'user-#{command}'" )
      end
    end
    return count
  end

  def rate_limits?( p4 )
    return true if p4.server_level >= RATE_LIMIT_SERVER_LEVEL
    puts "Skipping test, rate limits need a 2026.2 server"
    return false
  end

  def rpc_retries?
    return true if p4.respond_to?( :rpc_retries )
    puts "Skipping test, rpc_retries needs P4API 2026.2"
    return false
  end

  def wait_for_rate_limit( p4 )
    deadline = Time.now + 10
    while true
      begin
        p4.run_changes( '-m1' )
      rescue P4Exception
        return true if p4.errors.any? { |e| e.include?( 'rate limit' ) }
        raise
      end
      return false if Time.now > deadline
      sleep( 0.1 )
    end
  end

  def hold_rate_limit_slot( p4, seconds )
    group = p4.fetch_group( 'ratelimited' )
    group[ 'MaxCommands' ] = '1'
    group[ 'Users' ] = [ p4.user ]
    p4.save_group( group )
    slow_command_trigger( p4, 'counters', seconds )
    holder_log = File.join( server_root, 'holder.log' )
    options = { :out => holder_log, :err => holder_log }
    options[ :pgroup ] = true unless windows_test?
    load_path = $LOADED_FEATURES.grep( %r{/P4\.(rb|so|bundle)\z} ).collect do
      |f|
      File.dirname( f )
    end
    assert( ! load_path.empty?, "Cannot find the loaded P4Ruby files" )
    includes = load_path.uniq.collect { |dir| [ '-I', dir ] }.flatten
    return spawn( RbConfig.ruby, *includes, '-rP4', '-e', SLOT_HOLDER,
                  p4.port, p4.user, SUPER_PASSWORD, options )
  end

  def with_rate_limited_connection( seconds, prepare = nil )
    with_test_server do
      |p4, pid|
      if rate_limits?( p4 )
        prepare.call( p4 ) if prepare
        holder = hold_rate_limit_slot( p4, seconds )
        begin
          assert( wait_for_rate_limit( p4 ),
                  "The rate limit never refused a command" )
          assert_nil( Process.waitpid( holder, Process::WNOHANG ),
                      "The command holding the rate limit slot is not running: " +
                      File.read( File.join( server_root, 'holder.log' ) ) )
          yield p4, pid
        ensure
          stop_test_server( pid )
          begin
            Process.wait( holder )
          rescue Errno::ECHILD
          end
        end
      end
    end
  end

  def assert_cancelled( p4 )
    start = Time.now
    error = assert_raise( P4Exception ) do
      yield
    end
    assert( p4.errors.any? { |e| e.include?( 'Command cancelled' ) },
            "The cancel was not reported: #{p4.errors.inspect} #{error.message}" )
    return Time.now - start
  end

  def test_rate_limited_command_fails_by_default
    puts "30 - RPC retries test"
    with_rate_limited_connection( 4 ) do
      |p4, pid|
      before = command_starts( 'changes' )
      assert_raise( P4Exception ) { p4.run_changes }
      assert_equal( 1, p4.errors.length, p4.errors.inspect )
      assert( p4.errors[ 0 ].include?( 'rate limit' ), p4.errors.inspect )
      assert_equal( 1, command_starts( 'changes' ) - before,
                    "A command was retried with rpc_retries unset" )
    end
  end

  def test_rpc_retries_recover_from_rate_limit
    return unless rpc_retries?
    with_rate_limited_connection( 3 ) do
      |p4, pid|
      p4.rpc_retries = 10
      before = command_starts( 'changes' )
      p4.run_changes
      assert_equal( [], p4.errors )
      assert_equal( [], p4.warnings )
      assert( command_starts( 'changes' ) - before > 1,
              "The command was never refused, so nothing was retried" )
    end
  end

  def test_rpc_retries_report_only_the_last_rate_limit_error
    return unless rpc_retries?
    with_rate_limited_connection( 8 ) do
      |p4, pid|
      p4.rpc_retries = 2
      recorder = MessageRecorder.new
      before = command_starts( 'changes' )
      p4.handler = recorder
      begin
        assert_raise( P4Exception ) { p4.run_changes }
      ensure
        p4.handler = nil
      end
      assert_equal( 1, p4.errors.length, p4.errors.inspect )
      assert( p4.errors[ 0 ].include?( 'rate limit' ), p4.errors.inspect )
      assert_equal( 1, p4.messages.length, p4.messages.inspect )
      assert_equal( 1, recorder.messages.length, recorder.messages.inspect )
      assert( recorder.messages[ 0 ].include?( 'rate limit' ),
              recorder.messages.inspect )
      assert_equal( 3, command_starts( 'changes' ) - before,
                    "Not exactly one try and two retries" )
    end
  end

  def test_rpc_retries_resend_input
    return unless rpc_retries?
    with_rate_limited_connection( 3 ) do
      |p4, pid|
      p4.rpc_retries = 10
      before = command_starts( 'label -i' )
      p4.save_label( { 'Label' => 'retried', 'Owner' => p4.user,
                       'View' => [ '//depot/...' ] } )
      assert( command_starts( 'label -i' ) - before > 1,
              "The save was never refused, so nothing was retried" )
      assert_equal( [ 'retried' ],
                    p4.run_labels.collect { |label| label[ 'label' ] } )
    end
  end

  def test_rpc_retries_hide_retried_errors_from_handler
    return unless rpc_retries?
    save_label = lambda do
      |p4|
      p4.save_label( { 'Label' => 'listed', 'Owner' => p4.user,
                       'View' => [ '//depot/...' ] } )
    end
    with_rate_limited_connection( 3, save_label ) do
      |p4, pid|
      p4.rpc_retries = 10
      recorder = MessageRecorder.new
      before = command_starts( 'labels' )
      p4.handler = recorder
      begin
        labels = p4.run_labels
      ensure
        p4.handler = nil
      end
      assert( command_starts( 'labels' ) - before > 1,
              "The command was never refused, so nothing was retried" )
      assert_equal( [], recorder.messages )
      assert_equal( [], p4.errors )
      assert_equal( [ 'listed' ], labels.collect { |label| label[ 'label' ] } )
      assert( p4.connected?, "The connection was lost after the retry" )
      assert_equal( 'listed', p4.run_labels[ 0 ][ 'label' ] )
    end
  end

  def test_set_break_cancel_is_not_retried
    return unless rpc_retries?
    with_test_server do
      |p4, pid|
      p4.rpc_retries = 2
      slow_command_trigger( p4, 'counters', 5 )
      before = command_starts( 'counters' )
      deadline = Time.now + 0.3
      p4.set_break( lambda { Time.now < deadline } )
      elapsed = assert_cancelled( p4 ) { p4.run_counters }
      assert( elapsed < 4, "set_break did not interrupt the running command" )
      assert_equal( 1, command_starts( 'counters' ) - before,
                    "The cancelled command was sent again" )
      p4.set_break( nil )
      assert( p4.connected?, "Not reconnected after the cancel" )
      p4.run_depots
      assert_equal( 2, p4.rpc_retries )
    end
  end

  def test_rpc_retries_do_not_retry_a_dropped_connection
    return unless rpc_retries?
    with_test_server do
      |p4, pid|
      p4.rpc_retries = 2
      slow_command_trigger( p4, 'counters', 5 )
      p4.set_break( lambda { stop_test_server( pid ); true } )
      assert_raise( P4Exception ) { p4.run_counters }
      assert( p4.errors.length > 0, "The dropped connection was not reported" )
      assert( ! p4.errors.any? { |e| e.include?( 'Connect to server failed' ) },
              "The command was retried after its connection dropped: #{p4.errors.inspect}" )
    end
  end

  def test_rpc_retries_still_apply_after_cancel
    return unless rpc_retries?
    with_rate_limited_connection( 4 ) do
      |p4, pid|
      p4.rpc_retries = 10
      deadline = Time.now + 0.3
      p4.set_break( lambda { Time.now < deadline } )
      assert_cancelled( p4 ) { p4.run_counters }
      p4.set_break( nil )
      before = command_starts( 'changes' )
      p4.run_changes
      assert_equal( [], p4.errors )
      assert( command_starts( 'changes' ) - before > 1,
              "The command after the cancel was not retried" )
    end
  end

  def test_rpc_retries_attribute
    unless p4.respond_to?( :rpc_retries )
      assert( ! p4.respond_to?( :rpc_retries= ) )
      assert( ! p4.respond_to?( :access_token= ) )
      assert_raise( NameError ) { p4.rpc_retries = 1 }
      assert_raise( NameError ) { p4.access_token = 'x' }
      puts "Skipping test, rpc_retries needs P4API 2026.2"
      return
    end
    assert_equal( 0, p4.rpc_retries )
    p4.rpc_retries = 3
    assert( p4.connect, "Failed to connect to Perforce server" )
    assert_equal( 3, p4.rpc_retries )
    assert_raise( P4Exception ) { p4.rpc_retries = -1 }
    assert_raise( TypeError ) { p4.rpc_retries = 'many' }
    assert_equal( 3, p4.rpc_retries )
    p4.disconnect
    assert( p4.connect, "Failed to reconnect to Perforce server" )
    assert_equal( 3, p4.rpc_retries )
    p4.rpc_retries = 0
    assert_equal( 0, p4.rpc_retries )
  end

  def test_access_token_is_write_only
    unless p4.respond_to?( :access_token= )
      puts "Skipping test, access_token needs P4API 2026.2"
      return
    end
    secret = 'p4ruby-test-access-token'
    assert( p4.connect, "Failed to connect to Perforce server" )
    p4.access_token = secret
    assert( ! p4.respond_to?( :access_token ),
            "The access token can be read back" )
    assert( ! p4.inspect.include?( secret ), "inspect showed the access token" )
    error = assert_raise( TypeError ) { p4.access_token = [ secret ] }
    assert( ! error.message.include?( secret ),
            "The exception showed the access token" )
    p4.access_token = nil
    p4.access_token = ''
  end

  def test_access_token_is_sent_to_the_server
    unless p4.respond_to?( :access_token= )
      puts "Skipping test, access_token needs P4API 2026.2"
      return
    end
    if ENV[ 'P4ACCESSTOKEN' ]
      puts "Skipping test, P4ACCESSTOKEN is set in this environment"
      return
    end
    assert( @p4.connect, "Failed to connect to Perforce server" )
    unless rate_limits?( @p4 )
      @p4.disconnect
      return
    end
    unused_port = free_port
    @p4.run_configure( 'set',
                       "any#auth.idp.issuer_url=http://127.0.0.1:#{unused_port}" )
    @p4.run_configure( 'set', 'any#auth.idp.audience=p4ruby-test' )
    @p4.disconnect

    with_test_server do
      |p4, pid|
      secret = 'p4ruby-test-access-token'
      rejected = 'IdP token validation failed'
      log = File.join( server_root, 'log' )

      token_p4 = P4.new
      token_p4.port = p4.port
      token_p4.user = p4.user
      token_p4.ticket_file = File.join( server_root, 'no-tickets' )
      token_p4.connect
      env_p4 = nil
      begin
        assert_raise( P4Exception ) { token_p4.run_depots }
        assert( ! File.read( log ).include?( rejected ),
                "A token reached the server before one was set" )

        token_p4.access_token = secret
        error = assert_raise( P4Exception ) { token_p4.run_depots }
        assert_equal( 1, File.read( log ).scan( rejected ).length,
                      "The access token did not reach the server" )
        assert( ! error.message.include?( secret ),
                "The exception showed the access token" )
        assert( ! token_p4.inspect.include?( secret ),
                "inspect showed the access token" )

        token_p4.access_token = nil
        assert_raise( P4Exception ) { token_p4.run_depots }
        assert_equal( 1, File.read( log ).scan( rejected ).length,
                      "A cleared access token still reached the server" )

        token_p4.access_token = secret
        token_p4.access_token = ''
        assert_raise( P4Exception ) { token_p4.run_depots }
        assert_equal( 1, File.read( log ).scan( rejected ).length,
                      "An emptied access token still reached the server" )

        ENV[ 'P4ACCESSTOKEN' ] = secret
        env_p4 = P4.new
        env_p4.port = p4.port
        env_p4.user = p4.user
        env_p4.ticket_file = File.join( server_root, 'no-tickets' )
        env_p4.connect
        assert_raise( P4Exception ) { env_p4.run_depots }
        assert_equal( 2, File.read( log ).scan( rejected ).length,
                      "P4ACCESSTOKEN was not used without access_token" )

        env_p4.access_token = 'p4ruby-replaced-token'
        env_p4.access_token = nil
        assert_raise( P4Exception ) { env_p4.run_depots }
        assert_equal( 3, File.read( log ).scan( rejected ).length,
                      "Clearing access_token did not fall back to P4ACCESSTOKEN" )
      ensure
        ENV.delete( 'P4ACCESSTOKEN' )
        env_p4.disconnect if env_p4 && env_p4.connected?
        token_p4.disconnect if token_p4.connected?
      end
    end
  end

end
