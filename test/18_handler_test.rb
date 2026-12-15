# vim:ts=2:sw=2:et:
#-------------------------------------------------------------------------------
# Copyright (c) 2010, Perforce Software, Inc.  All rights reserved.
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

class TC_OutputHandler < Test::Unit::TestCase

  include P4RubyTest

  class MyOutputHandler < P4::OutputHandler
    def initialize
      @statOutput = Array.new
      @infoOutput = Array.new
      @msgOutput = Array.new
    end

    attr_reader :statOutput, :infoOutput, :msgOutput

    def outputStat( stat )
      @statOutput.push( stat )
      return P4::HANDLED
    end

    def outputInfo( info )
      @infoOutput.push( info )
      return P4::HANDLED
    end

    def outputMessage( msg )
      @msgOutput.push( msg )
      return P4::HANDLED
    end
  end

  class CallbackHandler < P4::OutputHandler
    attr_reader :calls

    def initialize( &callback )
      @callback = callback
      @calls = 0
    end

    def outputStat( stat )
      @calls += 1
      @callback.call( stat )
    end

    def outputMessage( msg )
      @calls += 1
      @callback.call( msg )
    end
  end

  class HandlerAbort < Exception
  end

  class RescuingProgress < P4::Progress
    attr_reader :calls

    def initialize
      @calls = 0
    end

    def init( type )
      rescue_inside
    end

    def description( desc, units )
      rescue_inside
    end

    def total( total )
      rescue_inside
    end

    def update( position )
      rescue_inside
    end

    def done( fail )
      rescue_inside
    end

    def rescue_inside
      @calls += 1
      Integer( "not a number" ) rescue nil
    end
  end

  def name
    "Test output handler"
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
      yield p4
    ensure
      begin
        p4.handler = nil
        p4.progress = nil
        p4.disconnect if p4.connected?
      rescue P4Exception, StandardError
      end
      stop_test_server( pid )
    end
  end

  def create_counters( p4, count )
    count.times { |i| p4.run_counter( "handler-counter-#{i}", i.to_s ) }
  end

  def assert_usable( p4 )
    p4.handler = nil
    assert( p4.connected?, "The connection was lost" )
    counters = p4.run_counters
    assert_kind_of( Array, counters, "The P4 object no longer runs commands" )
    assert( counters.length > 0, "No counters returned after the exception" )
  end

  def test_handler_exception_propagates
    with_test_server do
      |p4|
      create_counters( p4, 10 )
      handler = CallbackHandler.new { raise ArgumentError, "handler failed" }
      p4.handler = handler
      error = assert_raise( ArgumentError ) { p4.run_counters }
      assert_equal( "handler failed", error.message )
      assert_equal( 1, handler.calls, "The handler ran again after it raised" )
      assert_usable( p4 )
    end
  end

  def test_handler_exception_in_output_message_propagates
    with_test_server do
      |p4|
      create_counters( p4, 1 )
      p4.handler = CallbackHandler.new { raise ArgumentError, "message failed" }
      error = assert_raise( ArgumentError ) do
        p4.run_files( "//depot/missing/..." )
      end
      assert_equal( "message failed", error.message )
      assert_usable( p4 )
    end
  end

  def test_handler_non_standard_error_propagates
    with_test_server do
      |p4|
      create_counters( p4, 3 )
      p4.handler = CallbackHandler.new { raise HandlerAbort, "not a StandardError" }
      assert_raise( HandlerAbort ) { p4.run_counters }
      assert_usable( p4 )
    end
  end

  def test_handler_exception_at_exception_level_zero
    with_test_server do
      |p4|
      create_counters( p4, 3 )
      p4.exception_level = 0
      p4.handler = CallbackHandler.new { raise ArgumentError, "level zero" }
      assert_raise( ArgumentError ) { p4.run_counters }
      assert_usable( p4 )
    end
  end

  def test_handler_throw_reaches_catch
    with_test_server do
      |p4|
      create_counters( p4, 3 )
      value = catch( :stop ) do
        p4.handler = CallbackHandler.new { throw :stop, :thrown }
        p4.run_counters
        :completed
      end
      assert_equal( :thrown, value,
                    "throw from the handler did not reach its catch" )
      assert_usable( p4 )
    end
  end

  def test_handler_throw_skips_progress
    with_test_server do
      |p4|
      create_counters( p4, 1 )
      p4.cwd = client_root
      p4.client = name.downcase.gsub( ' ', '-' )
      spec = p4.fetch_client
      spec._root = client_root
      p4.save_client( spec )
      dir = File.join( client_root, "progress_files" )
      Dir.mkdir( dir )
      20.times do
        |i|
        File.open( File.join( dir, "f#{i}.txt" ), "w" ) { |f| f.write( "*" * 4096 ) }
      end
      p4.run_add( File.join( dir, "..." ) )
      p4.progress = RescuingProgress.new
      value = catch( :stop ) do
        p4.handler = CallbackHandler.new { throw :stop, :thrown }
        p4.run_submit( "-d", "Throw from the handler" )
        :completed
      end
      assert_equal( :thrown, value,
                    "throw from the handler did not reach its catch" )
      p4.progress = nil
      assert_usable( p4 )
    end
  end

  def test_handler_non_integer_return_raises
    with_test_server do
      |p4|
      create_counters( p4, 3 )
      [ nil, "1", true ].each do
        |value|
        p4.handler = CallbackHandler.new { value }
        assert_raise( TypeError, "Returning #{value.inspect} was accepted" ) do
          p4.run_counters
        end
        assert_usable( p4 )
      end
    end
  end

  def test_handler_exception_survives_gc
    with_test_server do
      |p4|
      create_counters( p4, 20 )
      p4.handler = CallbackHandler.new do
        GC.stress = true
        raise ArgumentError, "collected?"
      end
      begin
        error = assert_raise( ArgumentError ) { p4.run_counters }
      ensure
        GC.stress = false
      end
      assert_equal( "collected?", error.message )
      assert_usable( p4 )
    end
  end

  def test_outputHandler
    puts "18 - Output handler test"
    h = P4::ReportHandler.new
    assert( h.class == P4::ReportHandler, "Failed to create P4::OutputHandler" )
    assert( p4, "Failed to create Perforce client" )

    begin
      assert( p4.connect, "Failed to connect to Perforce server" )
      assert( create_client, "Failed to create test workspace" )

      # Create a set of files to add, that can then be queried with our new
      # handler
      dir = "handler_files"
      Dir.mkdir( dir )
      files = %w{ foo bar baz }
      files.each do
        |fn|
        fn = "#{dir}/#{fn}.txt"
        File.open( fn, "w" ) do
          |f|
          f.puts( "This is a test file" )
        end
        p4.run_add( fn )
      end
      assert( p4.run_opened.length == 3, "Unexpected number of open files" )

      change = p4.fetch_change
      assert( change.kind_of?( P4::Spec ), "Change form is not a spec" )
      change._description = "Add some test files\n"
      assert( change._description == "Add some test files\n",
             "Change description not set properly" )
      assert_submit( p4, "Failed to add files", change )

      # Ensure no files are open
      assert( p4.run_opened.length == 0 )

      # Create an instance of our new output handler
      h = MyOutputHandler.new
      assert( h.class == MyOutputHandler, "Failed to create MyOutputHandler" )

      # Check that the output goes into the Handler object and that the
      # Handler object contains the correct number of files
      p4.with_handler( h ) do
        assert_equal( 0, p4.run_files( "#{dir}/..." ).length, "Does not return empty list")
      end
      assert_equal( files.length, h.statOutput.length, "Less files than expected" )
      assert_equal( 0, h.msgOutput.length, "Unexpected messages" )
    ensure
      p4.disconnect
    end
  end

  #
  # Local method to help ensure submits are working
  #
  def assert_submit( p4, msg, *args )
    assert_block( msg ) do
      begin
        result = p4.run_submit( args )
        if( result[-1].has_key?( 'submittedChange' ) )
          true
        else
          false
        end
      rescue P4Exception
        false
      end
    end
  end

end
