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

require 'socket'

class DeadlineKeepAlive
  attr_reader :calls

  def initialize( seconds )
    @calls = 0
    extend_deadline( seconds )
  end

  def extend_deadline( seconds )
    @deadline = Time.now + seconds
  end

  def is_alive
    @calls += 1
    return Time.now < @deadline
  end
end

class PreferIsAlive
  def is_alive
    return false
  end

  def call
    return true
  end
end

class TC_SetBreak < Test::Unit::TestCase

  include P4RubyTest

  class CancelOnBinary < P4::OutputHandler
    def outputBinary( data )
      return P4::CANCEL
    end
  end

  class FlagOnBinary < P4::OutputHandler
    attr_reader :seen

    def initialize
      @seen = false
    end

    def outputBinary( data )
      @seen = true
      return P4::REPORT
    end
  end

  BINARY_SIZE = 16 * 1024 * 1024

  def name
    "Test set break"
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

  def submit_binary_file( p4, filename, size )
    p4.cwd = client_root
    p4.client = name.downcase.gsub( ' ', '-' )
    spec = p4.fetch_client
    spec._root = client_root
    p4.save_client( spec )
    path = File.join( client_root, filename )
    File.open( path, 'wb' ) do
      |f|
      f.write( ( 0..255 ).to_a.pack( 'C*' ) * ( size / 256 ) )
    end
    p4.run_add( '-tbinary', path )
    p4.run_submit( '-d', "Add #{filename}" )
    return "//depot/#{filename}"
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

  def assert_reconnected( p4 )
    assert( p4.connected?, "Not reconnected after the cancel" )
    p4.run_depots
    assert( p4.connected?, "Connection lost again after the cancel" )
  end

  def binary_length( results )
    return results.inject( 0 ) do
      |total, r|
      r.kind_of?( String ) ? total + r.length : total
    end
  end

  def test_set_break_cancels_running_command
    puts "29 - Set break test"
    with_test_server do
      |p4, pid|
      slow_command_trigger( p4, 'counters', 5 )
      ka = DeadlineKeepAlive.new( 0.3 )
      p4.set_break( ka )
      elapsed = assert_cancelled( p4 ) { p4.run_counters }
      assert( elapsed < 4, "set_break did not interrupt the running command" )
      assert( ka.calls > 0, "The break was never polled" )
      p4.set_break( nil )
      assert_reconnected( p4 )
    end
  end

  def test_set_break_lets_command_finish_while_alive
    with_test_server do
      |p4, pid|
      slow_command_trigger( p4, 'counters', 1 )
      ka = DeadlineKeepAlive.new( 3600 )
      p4.set_break( ka )
      p4.run_counters
      assert( ka.calls > 0, "The break was never polled" )
      assert_equal( [], p4.errors, "A break that stayed alive reported errors" )
    end
  end

  def test_set_break_nil_removes_the_break
    with_test_server do
      |p4, pid|
      slow_command_trigger( p4, 'counters', 1 )
      p4.set_break( DeadlineKeepAlive.new( -1 ) )
      p4.set_break( nil )
      p4.run_counters
      assert_equal( [], p4.errors, "set_break(nil) did not remove the break" )
    end
  end

  def test_set_break_before_connect
    with_test_server do
      |p4, pid|
      slow_command_trigger( p4, 'counters', 5 )
      p4.disconnect
      ka = DeadlineKeepAlive.new( 3600 )
      p4.set_break( ka )
      p4.connect
      ka.extend_deadline( 0.3 )
      elapsed = assert_cancelled( p4 ) { p4.run_counters }
      assert( elapsed < 4,
              "A break set before connect did not interrupt the command" )
    end
  end

  def test_set_break_stays_in_effect_after_reconnect
    with_test_server do
      |p4, pid|
      slow_command_trigger( p4, 'counters', 5 )
      ka = DeadlineKeepAlive.new( 0.3 )
      p4.set_break( ka )
      assert_cancelled( p4 ) { p4.run_counters }
      ka.extend_deadline( 0.3 )
      elapsed = assert_cancelled( p4 ) { p4.run_counters }
      assert( elapsed < 4, "The break stopped working after the reconnect" )
      p4.set_break( nil )
      assert_reconnected( p4 )
    end
  end

  def test_set_break_survives_disconnect_and_connect
    with_test_server do
      |p4, pid|
      slow_command_trigger( p4, 'counters', 5 )
      ka = DeadlineKeepAlive.new( 3600 )
      p4.set_break( ka )
      p4.disconnect
      p4.connect
      ka.extend_deadline( 0.3 )
      elapsed = assert_cancelled( p4 ) { p4.run_counters }
      assert( elapsed < 4, "disconnect and connect removed the break" )
    end
  end

  def test_set_break_works_with_output_handler
    with_test_server do
      |p4, pid|
      slow_command_trigger( p4, 'counters', 5 )
      ka = DeadlineKeepAlive.new( 0.3 )
      p4.set_break( ka )
      p4.handler = P4::OutputHandler.new
      elapsed = assert_cancelled( p4 ) { p4.run_counters }
      assert( elapsed < 4, "Setting an output handler removed the break" )
      p4.handler = nil
      ka.extend_deadline( 0.3 )
      elapsed = assert_cancelled( p4 ) { p4.run_counters }
      assert( elapsed < 4, "Clearing the output handler removed the break" )
    end
  end

  def test_output_handler_cancel_reconnects
    with_test_server do
      |p4, pid|
      depot_file = submit_binary_file( p4, 'handler_cancel.bin', BINARY_SIZE )
      p4.handler = CancelOnBinary.new
      results = p4.run( 'print', '-q', depot_file )
      received = binary_length( results )
      assert_equal( [], p4.errors, "A handler CANCEL must not report an error" )
      assert( received > 0, "Output received before the cancel was discarded" )
      assert( received < BINARY_SIZE,
              "The handler cancel did not interrupt the command" )
      p4.handler = nil
      assert_reconnected( p4 )
    end
  end

  def test_output_handler_cancel_with_break_set
    with_test_server do
      |p4, pid|
      depot_file = submit_binary_file( p4, 'handler_cancel.bin', BINARY_SIZE )
      p4.set_break( DeadlineKeepAlive.new( 3600 ) )
      p4.handler = CancelOnBinary.new
      results = p4.run( 'print', '-q', depot_file )
      received = binary_length( results )
      assert_equal( [], p4.errors, "A handler CANCEL must not report an error" )
      assert( received > 0, "Output received before the cancel was discarded" )
      assert( received < BINARY_SIZE,
              "The handler cancel did not work with a break set" )
      p4.handler = nil
      assert_reconnected( p4 )
    end
  end

  def test_cancel_keeps_output_at_exception_level_zero
    with_test_server do
      |p4, pid|
      depot_file = submit_binary_file( p4, 'level0_cancel.bin', BINARY_SIZE )
      p4.exception_level = 0
      handler = FlagOnBinary.new
      p4.handler = handler
      p4.set_break( lambda { ! handler.seen } )
      results = p4.run( 'print', '-q', depot_file )
      received = binary_length( results )
      assert( received > 0, "Output received before the cancel was discarded" )
      assert( received < BINARY_SIZE, "The break did not interrupt the command" )
      assert( p4.errors.any? { |e| e.include?( 'Command cancelled' ) },
              "The cancel was not reported at exception_level 0: #{p4.errors.inspect}" )
      p4.set_break( nil )
      p4.handler = nil
      assert_reconnected( p4 )
    end
  end

  def test_set_break_cancel_at_exception_level_zero
    with_test_server do
      |p4, pid|
      slow_command_trigger( p4, 'counters', 5 )
      p4.exception_level = 0
      p4.set_break( DeadlineKeepAlive.new( 0.3 ) )
      start = Time.now
      p4.run_counters
      assert( Time.now - start < 4,
              "set_break did not interrupt the command at exception_level 0" )
      assert( p4.errors.any? { |e| e.include?( 'Command cancelled' ) },
              "The cancel was not reported at exception_level 0: #{p4.errors.inspect}" )
      p4.set_break( nil )
      assert_reconnected( p4 )
    end
  end

  def test_cancel_reports_reconnect_failure
    with_test_server do
      |p4, pid|
      slow_command_trigger( p4, 'counters', 5 )
      p4.set_break( lambda { stop_test_server( pid ); false } )
      assert_raise( P4Exception ) { p4.run_counters }
      assert( p4.errors.any? { |e| e.include?( 'Command cancelled' ) },
              "The cancel was not reported: #{p4.errors.inspect}" )
      assert( p4.errors.any? { |e| e.include?( 'Connect to server failed' ) },
              "The failed reconnect was not reported: #{p4.errors.inspect}" )
      assert( ! p4.connected?, "Reported connected after a failed reconnect" )
    end
  end

  def test_set_break_callback_exception_propagates
    with_test_server do
      |p4, pid|
      slow_command_trigger( p4, 'counters', 5 )
      p4.set_break( lambda { raise ArgumentError, "break callback failed" } )
      start = Time.now
      assert_raise( ArgumentError ) { p4.run_counters }
      assert( Time.now - start < 4,
              "A failing break callback did not stop the command" )
      p4.set_break( nil )
      assert_reconnected( p4 )
    end
  end

  def test_set_break_replaced_inside_callback
    with_test_server do
      |p4, pid|
      slow_command_trigger( p4, 'counters', 5 )
      p4.set_break( lambda do
        p4.set_break( nil )
        raise ArgumentError, "replaced inside the callback"
      end )
      assert_raise( ArgumentError ) { p4.run_counters }
      assert_reconnected( p4 )
      start = Time.now
      p4.run_counters
      assert( Time.now - start > 4,
              "The removed break still interrupted the command" )
    end
  end

  def test_set_break_with_missing_input
    with_test_server do
      |p4, pid|
      p4.set_break( DeadlineKeepAlive.new( 3600 ) )
      p4.input = []
      assert_raise( P4Exception ) { p4.run( 'user', '-i' ) }
      assert( p4.connected?, "The connection was lost" )
    end
  end

  def test_set_break_survives_gc
    with_test_server do
      |p4, pid|
      slow_command_trigger( p4, 'counters', 5 )
      deadline = Time.now + 0.3
      p4.set_break( lambda { Time.now < deadline } )
      5.times { GC.start }
      elapsed = assert_cancelled( p4 ) { p4.run_counters }
      assert( elapsed < 4, "A break collected by the GC did not cancel" )
      p4.set_break( nil )
      assert_reconnected( p4 )
    end
  end

  def test_set_break_nil_and_zero_cancel
    with_test_server do
      |p4, pid|
      slow_command_trigger( p4, 'counters', 5 )
      [ nil, 0 ].each do
        |value|
        p4.set_break( lambda { value } )
        elapsed = assert_cancelled( p4 ) { p4.run_counters }
        assert( elapsed < 4, "A break returning #{value.inspect} did not cancel" )
      end
      p4.set_break( nil )
      assert_reconnected( p4 )
    end
  end

  def test_set_break_throw_reaches_catch
    with_test_server do
      |p4, pid|
      slow_command_trigger( p4, 'counters', 5 )
      start = Time.now
      value = catch( :stop ) do
        p4.set_break( lambda { throw :stop, :thrown } )
        p4.run_counters
        :completed
      end
      assert_equal( :thrown, value, "throw from the break did not reach its catch" )
      assert( Time.now - start < 4, "throw from the break did not stop the command" )
      p4.set_break( nil )
      assert_reconnected( p4 )
    end
  end

  def return_from_break( p4 )
    p4.set_break( proc { return :returned } )
    p4.run_counters
    :completed
  end

  def test_set_break_proc_return_leaves_the_method
    with_test_server do
      |p4, pid|
      slow_command_trigger( p4, 'counters', 5 )
      assert_equal( :returned, return_from_break( p4 ) )
      p4.set_break( nil )
      assert_reconnected( p4 )
    end
  end

  def test_set_break_thread_kill_kills_the_thread
    with_test_server do
      |p4, pid|
      slow_command_trigger( p4, 'counters', 5 )
      thread = Thread.new do
        p4.set_break( lambda { Thread.current.kill } )
        p4.run_counters
        :completed
      end
      assert_nil( thread.value, "The thread was not killed by the break" )
      assert_equal( false, thread.status )
      p4.set_break( nil )
      assert_reconnected( p4 )
    end
  end

  def connect_with_break_and_drop( port, user )
    other = P4.new
    other.port = port
    other.user = user
    other.password = SUPER_PASSWORD
    other.connect
    other.set_break( lambda { true } )
    return nil
  end

  def test_set_break_collected_while_connected
    with_test_server do
      |p4, pid|
      connect_with_break_and_drop( p4.port, p4.user )
      3.times do
        GC.start
        GC.compact if GC.respond_to?( :compact )
      end
      p4.run_depots
      assert( p4.connected?, "The connection was lost" )
    end
  end

  def test_set_break_prefers_is_alive_over_call
    with_test_server do
      |p4, pid|
      slow_command_trigger( p4, 'counters', 5 )
      p4.set_break( PreferIsAlive.new )
      elapsed = assert_cancelled( p4 ) { p4.run_counters }
      assert( elapsed < 4, "is_alive was not used when the break has both methods" )
      p4.set_break( nil )
      assert_reconnected( p4 )
    end
  end

  def test_set_break_rejects_object_without_is_alive_or_call
    assert_raise( TypeError ) { p4.set_break( 42 ) }
    assert_raise( TypeError ) { p4.set_break( Object.new ) }
  end

end
