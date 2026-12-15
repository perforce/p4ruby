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

class TC_GCWrap < Test::Unit::TestCase

  include P4RubyTest

  NEW_SCRIPT = <<~'RUBY'
    require 'P4'
    200.times do
      GC.stress = true
      p4 = P4.new
      GC.stress = false
      GC.start
      [ p4.errors, p4.warnings, p4.messages, p4.track_output ].each do
        |a|
        raise "not an empty Array: #{a.class}" unless a.instance_of?( Array ) && a.empty?
      end
      begin
        p4.server_level
        raise 'server_level succeeded'
      rescue P4Exception
      end
    end
    puts 'P4_NEW_OK'
  RUBY

  RESOLVE_SCRIPT = <<~'RUBY'
    require 'P4'
    p4 = P4.new
    p4.port = ENV[ 'GC_P4PORT' ]
    p4.client = ENV[ 'GC_P4CLIENT' ]
    p4.connect
    infos = []
    GC.stress = true
    p4.run_resolve( ARGV[ 0 ] ) do
      |md|
      GC.start
      infos << md.info.class
      'ay'
    end
    GC.stress = false
    GC.start
    puts "MERGEDATA_OK #{infos.inspect}"
  RUBY

  def name
    "Test GC Wrap"
  end

  def run_script( script, args = [], env = {} )
    path = File.join( test_root, 'gc_child.rb' )
    out = File.join( test_root, 'gc_child.out' )
    File.write( path, script )
    includes = $LOAD_PATH.flat_map { |d| [ '-I', d ] }
    pid = spawn( env, RbConfig.ruby, *includes, path, *args,
                 :out => out, :err => [ :child, :out ], :chdir => test_root )
    status = nil
    deadline = Time.now + 120
    while status.nil?
      _, status = Process.wait2( pid, Process::WNOHANG )
      next unless status.nil?
      if Time.now > deadline
        if windows_test?
          system( "taskkill /f /t /pid #{pid}", out: File::NULL, err: File::NULL )
        else
          Process.kill( 'KILL', pid )
        end
        Process.wait( pid )
        flunk( "the child hung\n#{File.read( out )}" )
      end
      sleep( 0.2 )
    end
    output = File.read( out )
    File.unlink( path, out )
    assert( status.success?, "the child failed (#{status.inspect})\n#{output}" )
    return output
  end

  def test_new_survives_gc_during_construction
    output = run_script( NEW_SCRIPT )
    assert( output.include?( 'P4_NEW_OK' ), output )
  end

  def test_merge_data_survives_gc_during_construction
    @p4.connect
    create_client
    file = File.join( client_root, "gc.txt" )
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
    output = run_script( RESOLVE_SCRIPT, [ file ],
                         { 'GC_P4PORT' => @p4.port, 'GC_P4CLIENT' => @p4.client } )
    assert( output.include?( 'MERGEDATA_OK [Array]' ), output )
  end
end
