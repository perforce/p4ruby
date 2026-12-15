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

class TC_ConnectGuard < Test::Unit::TestCase

  include P4RubyTest

  CHILD_SCRIPT = <<~'RUBY'
    require 'P4'
    action, callback, path = ARGV
    p4 = P4.new
    p4.port = ENV[ 'GUARD_P4PORT' ]
    p4.client = ENV[ 'GUARD_P4CLIENT' ]
    p4.connect
    calls = 0
    once = lambda do
      calls += 1
      next unless calls == 1
      case action
      when 'disconnect' then p4.disconnect
      when 'connect' then p4.connect
      when 'disconnect_connect'
        p4.disconnect
        p4.connect
      end
    end
    begin
      case callback
      when 'handler'
        p4.handler = Class.new( P4::OutputHandler ) do
          define_method( :outputStat ) { |s| once.call; P4::REPORT }
          define_method( :outputInfo ) { |s| once.call; P4::REPORT }
          define_method( :outputMessage ) { |s| once.call; P4::REPORT }
        end.new
        p4.run_fstat( '//...' )
      when 'break'
        p4.set_break( lambda { once.call; true } )
        p4.run_fstat( '//...' )
      when 'progress'
        p4.progress = Class.new( P4::Progress ) do
          define_method( :init ) { |t| once.call }
          define_method( :description ) { |d, u| once.call }
          define_method( :total ) { |t| once.call }
          define_method( :update ) { |p| once.call }
          define_method( :done ) { |f| once.call }
        end.new
        p4.run_submit( '-d', "guard #{action}" )
      when 'resolver'
        p4.run_resolve( path ) { |md| once.call; 'ay' }
      end
      puts "RETURNED calls=#{calls}"
    rescue Exception => e
      puts "RAISED #{e.class}: #{e.message.lines.first.to_s.strip}"
    end
    puts "CONNECTED #{p4.connected?}"
    p4.connect unless p4.connected?
    p4.handler = nil
    p4.set_break( nil )
    p4.progress = nil
    p4.run_info
    puts "INFO_OK"
    p4.disconnect
  RUBY

  ACTIONS = %w( disconnect connect disconnect_connect )

  def name
    "Test Connect Guard"
  end

  def setup
    super
    @child_pid = nil
    @server_pid = nil
    start_test_server
    create_client
    @script = File.join( test_root, 'guard_child.rb' )
    File.write( @script, CHILD_SCRIPT )
  end

  def teardown
    kill_tree( @child_pid )
    @child_pid = nil
    begin
      @p4.disconnect if @p4.connected?
    rescue P4Exception, StandardError
    end
    kill_tree( @server_pid )
    @server_pid = nil
    FileUtils.rm_f( Dir.glob( File.join( test_root, 'guard_*' ) ) )
    super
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
    @server_pid = spawn( %(#{@@P4D} -r #{server_root} -L log -p localhost:#{port}),
                         options )
    @p4.port = "localhost:#{port}"
    @p4.password = SUPER_PASSWORD
    deadline = Time.now + 10
    begin
      @p4.connect
    rescue P4Exception
      raise if Time.now > deadline
      sleep( 0.25 )
      retry
    end
    @p4.run_login
  end

  def kill_tree( pid )
    return if pid.nil?
    begin
      if windows_test?
        system( "taskkill /f /t /pid #{pid}", out: File::NULL, err: File::NULL )
      else
        Process.kill( 'KILL', -pid )
      end
      Process.wait( pid )
    rescue Errno::ESRCH, Errno::ECHILD, Errno::EPERM
    end
  end

  def submit_files( dir, count )
    path = File.join( client_root, dir )
    FileUtils.mkdir_p( path )
    count.times do
      |i|
      File.write( File.join( path, "file#{i}.txt" ), "*" * 4096 )
    end
    @p4.run_add( File.join( path, "..." ) )
    @p4.run_submit( "-d", "add #{dir}" )
  end

  def run_child( action, callback, path = '' )
    out = File.join( test_root, "guard_#{callback}_#{action}.out" )
    env = { 'GUARD_P4PORT' => @p4.port, 'GUARD_P4CLIENT' => @p4.client }
    includes = $LOAD_PATH.flat_map { |d| [ '-I', d ] }
    options = { :out => out, :err => [ :child, :out ], :chdir => client_root }
    options[ :pgroup ] = true unless windows_test?
    @child_pid = spawn( env, RbConfig.ruby, *includes, @script, action, callback,
                        path, options )
    status = nil
    deadline = Time.now + 60
    while status.nil?
      _, status = Process.wait2( @child_pid, Process::WNOHANG )
      next unless status.nil?
      if Time.now > deadline
        kill_tree( @child_pid )
        @child_pid = nil
        kill_tree( @server_pid )
        @server_pid = nil
        flunk( "#{callback}/#{action}: the child hung\n#{File.read( out )}" )
      end
      sleep( 0.2 )
    end
    @child_pid = nil
    output = File.read( out )
    assert( status.success?,
            "#{callback}/#{action}: the child failed (#{status.inspect})\n#{output}" )
    return output
  end

  def check( action, callback, path = '' )
    output = run_child( action, callback, path )
    expected = if action == 'connect'
      "RAISED P4Exception: [P4#connect] Can't connect while a command is running."
    else
      "RAISED P4Exception: [P4#disconnect] Can't disconnect while a command is running."
    end
    assert( output.include?( expected ),
            "#{callback}/#{action}: expected '#{expected}'\n#{output}" )
    assert( output.include?( "CONNECTED true" ),
            "#{callback}/#{action}: not connected after the command\n#{output}" )
    assert( output.include?( "INFO_OK" ),
            "#{callback}/#{action}: the object no longer runs commands\n#{output}" )
  end

  def prepare_handler( action )
    submit_files( "handler", 20 )
    return ''
  end

  def prepare_break( action )
    submit_files( "break", 20 )
    return ''
  end

  def prepare_progress( action )
    path = File.join( client_root, "progress" )
    FileUtils.mkdir_p( path )
    5.times { |i| File.write( File.join( path, "file#{i}.txt" ), "*" * 4096 ) }
    @p4.run_add( File.join( path, "..." ) )
    return ''
  end

  def prepare_resolver( action )
    file = File.join( client_root, "resolve.txt" )
    File.write( file, "one\n" )
    @p4.run_add( file )
    @p4.run_submit( "-d", "add" )
    @p4.run_edit( file )
    File.write( file, "one\ntwo\n" )
    @p4.run_submit( "-d", "edit" )
    @p4.run_sync( "#{file}#1" )
    @p4.run_edit( file )
    File.write( file, "zero\none\n" )
    @p4.run_sync( file )
    return file
  end

  %w( handler break progress resolver ).each do
    |callback|
    ACTIONS.each do
      |action|
      define_method( "test_#{action}_in_#{callback}" ) do
        path = send( "prepare_#{callback}", action )
        check( action, callback, path )
      end
    end
  end
end
