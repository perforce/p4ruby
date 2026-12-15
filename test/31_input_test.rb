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

class TC_Input < Test::Unit::TestCase

  include P4RubyTest

  class FailingToS
    def to_s
      raise ArgumentError, "to_s failed"
    end
  end

  class NonStringToS
    def to_s
      42
    end
  end

  class ThrowingToS
    def to_s
      throw :stop, :thrown
    end
  end

  def name
    "Test input"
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
    p4.cwd = client_root
    p4.client = name.downcase.gsub( ' ', '-' )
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
        p4.input = nil
        p4.disconnect if p4.connected?
      rescue P4Exception, StandardError
      end
      stop_test_server( pid )
    end
  end

  def assert_usable( p4 )
    p4.input = nil
    assert( p4.connected?, "The connection was lost" )
    depots = p4.run_depots
    assert_kind_of( Array, depots, "The P4 object no longer runs commands" )
    assert( depots.length > 0, "No depots returned after the exception" )
  end

  def test_input_to_s_exception_propagates
    with_test_server do
      |p4|
      p4.input = FailingToS.new
      error = assert_raise( ArgumentError ) { p4.run( 'client', '-i' ) }
      assert_equal( "to_s failed", error.message )
      assert_usable( p4 )
    end
  end

  def test_input_failure_is_reported
    with_test_server do
      |p4|
      p4.exception_level = 0
      p4.input = FailingToS.new
      assert_raise( ArgumentError ) { p4.run( 'client', '-i' ) }
      errors = p4.errors.join( "\n" )
      assert( errors.include?( "Cannot convert input to a string" ),
              "The conversion failure was not reported: #{errors}" )
      assert_usable( p4 )
    end
  end

  def test_input_spec_failure_leaves_spec_unchanged
    with_test_server do
      |p4|
      spec = p4.fetch_client
      spec._root = client_root
      view = [ "//depot/a/... //#{p4.client}/a/...",
               "//depot/b/... //#{p4.client}/b/..." ]
      spec._view = view
      p4.save_client( spec )
      spec._view = [ view[ 0 ], 42 ]
      p4.input = spec
      assert_raise( TypeError ) { p4.run( 'client', '-i' ) }
      assert_usable( p4 )
      assert_equal( view, p4.fetch_client._view,
                    "A partly formatted form was sent to the server" )
    end
  end

  def test_missing_input_keeps_connection_usable
    with_test_server do
      |p4|
      p4.exception_level = 0
      p4.input = []
      p4.run( 'client', '-i' )
      assert( p4.errors.join( "\n" ).include?( "No user-input supplied" ),
              "The missing input was not reported: #{p4.errors.inspect}" )
      assert_usable( p4 )
    end
  end

  def test_input_to_s_non_string_raises
    with_test_server do
      |p4|
      p4.input = NonStringToS.new
      assert_raise( TypeError ) { p4.run( 'client', '-i' ) }
      assert_usable( p4 )
    end
  end

  def test_input_array_element_exception_propagates
    with_test_server do
      |p4|
      p4.input = [ FailingToS.new ]
      assert_raise( ArgumentError ) { p4.run( 'client', '-i' ) }
      assert_usable( p4 )
    end
  end

  def test_input_frozen_array_raises
    with_test_server do
      |p4|
      p4.input = [ "unused" ].freeze
      assert_raise( FrozenError ) { p4.run( 'client', '-i' ) }
      assert_usable( p4 )
    end
  end

  def test_input_spec_field_not_a_string_raises
    with_test_server do
      |p4|
      spec = p4.fetch_client
      spec._description = 42
      p4.input = spec
      assert_raise( TypeError ) { p4.run( 'client', '-i' ) }
      assert_usable( p4 )
    end
  end

  def test_input_throw_reaches_catch
    with_test_server do
      |p4|
      value = catch( :stop ) do
        p4.input = ThrowingToS.new
        p4.run( 'client', '-i' )
        :completed
      end
      assert_equal( :thrown, value, "throw from to_s did not reach its catch" )
      assert_usable( p4 )
    end
  end

  def test_hash_input_to_prompt_is_reported
    with_test_server do
      |p4|
      p4.exception_level = 0
      p4.input = { "Password" => "unused" }
      p4.run( 'login' )
      assert( p4.errors.join( "\n" ).include?( "No specdef available" ),
              "The unusable hash input was not reported: #{p4.errors.inspect}" )
      assert_usable( p4 )
    end
  end

  def test_prompt_input_exception_propagates
    with_test_server do
      |p4|
      p4.input = FailingToS.new
      assert_raise( ArgumentError ) { p4.run( 'login' ) }
      assert_usable( p4 )
    end
  end

end
