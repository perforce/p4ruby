# vim:ts=2:sw=2:et:
#-------------------------------------------------------------------------------
# Copyright (c) 2012, Perforce Software, Inc.  All rights reserved.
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

class TC_Progress < Test::Unit::TestCase

  include P4RubyTest
  class SubmitProgress < P4::Progress
    def initialize
      @types = Array.new
      @descs = Array.new
      @totals = Array.new
      @positions = Array.new
      @fails = Array.new
    end

    attr_reader :types, :descs, :totals, :positions, :fails

    def init( type )
      @types.push( type )
    end

    def description( desc, units )
      h = { desc => units }
      @descs.push( h )
    end

    def update( position )
      @positions.push( position )
    end

    def total( total_data )
      @totals.push( total_data )
    end

    def done( fail )
      @fails.push( fail )
    end
  end

  class SyncHandler < P4::OutputHandler
    def initialize
      @totalFiles = 0
      @totalSizes = 0
    end

    attr_reader :totalFiles, :totalSizes

    def outputStat( stat )
      @totalFiles = stat[ "totalFileCount" ].to_i if( stat.include?( "totalFileCount" ) )
      @totalSizes = stat[ "totalFileSize" ].to_i if( stat.include?( "totalFileSize" ) )
      return P4::HANDLED
    end

    def outputInfo( info )
      return P4::HANDLED
    end

    def outputMessage( msg )
      return P4::HANDLED
    end
  end

  class SyncProgress < P4::Progress
    def initialize
      @type = 0
      @position = 0
      @fail = 0
    end

    attr_reader :position

    def init( type )
      @type = type
    end

    def description( desc, units )
    end

    def update( position )
      @position = position
    end

    def total( total_data )
    end

    def done( fail )
      @fail = fail
    end

  end

  class FailingProgress < P4::Progress
    attr_reader :calls

    def initialize( failing )
      @failing = failing
      @calls = Hash.new( 0 )
    end

    def init( type )
      record( :init )
    end

    def description( desc, units )
      record( :description )
    end

    def total( total_data )
      record( :total )
    end

    def update( position )
      record( :update )
    end

    def done( fail )
      record( :done )
    end

    private

    def record( call )
      @calls[ call ] += 1
      raise ArgumentError, "#{call} failed" if call == @failing
    end
  end

  class ProgressWithoutUpdate < P4::Progress
    def init( type )
    end

    def description( desc, units )
    end

    def total( total_data )
    end

    def done( fail )
    end
  end

  def name
    "Test Progress API"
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
    spec = p4.fetch_client
    spec._root = client_root
    p4.save_client( spec )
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
        p4.progress = nil
        p4.disconnect if p4.connected?
      rescue P4Exception, StandardError
      end
      stop_test_server( pid )
    end
  end

  def add_progress_files( p4, dir )
    path = File.join( client_root, dir )
    Dir.mkdir( path )
    5.times do
      |i|
      File.open( File.join( path, "file#{i}.txt" ), "w" ) { |f| f.write( "*" * 4096 ) }
    end
    p4.run_add( File.join( path, "..." ) )
  end

  def test_progress_exception_propagates
    [ :init, :update, :done ].each do
      |failing|
      with_test_server do
        |p4|
        add_progress_files( p4, "progress_#{failing}" )
        progress = FailingProgress.new( failing )
        submitted = p4.run_changes( "-s", "submitted" ).length
        p4.progress = progress
        error = assert_raise( ArgumentError ) do
          p4.run_submit( "-d", "Progress #{failing} raises" )
        end
        p4.progress = nil
        assert_equal( submitted, p4.run_changes( "-s", "submitted" ).length,
                      "The submit was committed although P4::Progress##{failing} raised" )
        assert_equal( "#{failing} failed", error.message )
        assert_equal( 1, progress.calls[ failing ],
                      "P4::Progress##{failing} ran again after it raised" )
        assert_kind_of( Array, p4.run_info,
                        "The P4 object no longer runs commands after P4::Progress##{failing} raised" )
      end
    end
  end

  def test_progress_missing_method_raises
    with_test_server do
      |p4|
      add_progress_files( p4, "progress_missing" )
      p4.progress = ProgressWithoutUpdate.new
      error = assert_raise( P4Exception ) do
        p4.run_submit( "-d", "Progress without update" )
      end
      assert_match( /P4::Progress#update not implemented/, error.message )
      p4.progress = nil
      assert_kind_of( Array, p4.run_info,
                      "The P4 object no longer runs commands after the missing method" )
    end
  end

  def test_progress
    puts "21 - Progress test"
    assert( p4, "Failed to create Perforce client" )
    begin
      assert( p4.connect, "Failed to connect to Perforce server." )
      assert( create_client, "Failed to create test workspace" )
      if( p4.server_level >= 33 )

        #	Ensure that an exception is raised if progress is not set to a P4::Progress
        assert_raises P4Exception do
          p4.progress = Array.new
        end

        p4.progress = SubmitProgress.new

        #	Create some dummy files to test submit progress
        Dir.mkdir( "progress_test" )
        total = 50
        total.times do
          |i|
          fn = "progress_test/file#{i.to_s}.txt"
          File.open( fn, "w" ) do
            |f|
            f.puts( "*" * 1024 )
          end
          p4.run_add( fn )
        end
        assert( p4.run_opened.length == total, "Unexpected number of open files" )
        p4.run_submit( "-dSubmit some files." )

        assert_equal( total, p4.progress.types.length, "Did not receive #{total} progress init calls" )
        assert_equal( total, p4.progress.descs.length, "Did not receive #{total} progress desc calls" )
        assert_equal( total, p4.progress.totals.length, "Did not receive #{total} progress total calls" )
        assert_equal( total, p4.progress.positions.length, "Did not receive #{total} progress position calls" )
        assert_equal( total, p4.progress.fails.length, "Did not receive #{total} progress done calls" )

        # Ensure no files are open and that all files are present
        assert( p4.run_opened.length == 0 )
        assert( p4.run_files( 'progress_test/...' ).length == total )

        # Quiet sync surpressed all info messages prior to 2014.1, so
        # this test will fail against 2012.2 - 2013.3 servers.  Now skip
        # those versions as the behaviour in the server has changed.
        if( p4.server_level >= 37 )
          p4.handler = SyncHandler.new
          p4.progress = SyncProgress.new
          p4.run_sync( "-f", "-q", "//..." )
          assert_equal( p4.handler.totalFiles, p4.progress.position, "Total does not match position." )
        end
      end
    ensure
      p4.run_revert( "//..." ) unless p4.run_opened.empty?
      p4.disconnect if p4.connected?
    end
  end
end
