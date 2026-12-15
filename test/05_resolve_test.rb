# vim:ts=2:sw=2:et:
#-------------------------------------------------------------------------------
# Copyright (c) 1997-2007, Perforce Software, Inc.	All rights reserved.
#
# Redistribution and use in source and binary forms, with or without
# modification, are permitted provided that the following conditions are met:
#
# 1.  Redistributions of source code must retain the above copyright
#	  notice, this list of conditions and the following disclaimer.
#
# 2.  Redistributions in binary form must reproduce the above copyright
#	  notice, this list of conditions and the following disclaimer in the
#	  documentation and/or other materials provided with the distribution.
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

require 'objspace'
require 'socket'

class TC_Resolve < Test::Unit::TestCase

  include P4RubyTest

  def name
    "Test resolve operations"
  end

  def test_resolve
    puts "05 - Resolve test"
    assert(p4, "Failed to create Perforce client")

    begin
      test_dir = "test_resolve"
      Dir.mkdir(test_dir)
      file = "foo"
      bar = "bar"
      fname = File.join(test_dir, file)
      bname = File.join(test_dir, bar)

      assert(p4.connect, "Failed to connect to Perforce server")
      assert(create_client, "Failed to create test workspace")

      # Create the file to test resolve
      File.open(fname, 'w') { |fd| fd.puts("First Line!") }
      p4.run_add(fname)
      assert_equal(1, p4.run_opened.length, "Unexpected number of open files")

      change = p4.fetch_change
      assert_kind_of(P4::Spec, change, "Change form is not a P4::Spec")
      change._description = "First resolve submit"
      assert_equal("First resolve submit", change._description,
                   "Change description not set properly")
      assert_submit("Failed to add file", change)
      assert_equal(0, p4.run_opened.length, "Unexpected number of open files")

      # Create a second revision of the file
      p4.run_edit(fname)
      File.open(fname, "a") { |fd| fd.puts("Second Line.") }
      assert_equal(1, p4.run_opened.length, "Unexpected number of open files")

      change = p4.fetch_change
      assert_kind_of(P4::Spec, change, "Change form is not a P4::Spec")
      change._description = "Second resolve submit"
      assert_equal("Second resolve submit", change._description,
                   "Change description not set properly")
      assert_submit("Failed to add file", change)
      assert_equal(0, p4.run_opened.length, "Unexpected number of open files")

      assert_nothing_raised("Problem scheduling resolve for {#fname}") do
        #	Now sync to rev #1
        p4.run_sync(fname + "#1")

        #	open the file for edit and sync to schedule a resolve
        p4.run_edit(fname)
        p4.run_sync(fname)
      end

      # ...and test a standard resolve
      p4.run_resolve do |md|
        client = p4.client
        assert(md.class == P4::MergeData, "Merge data wasn't a P4::MergeData object")
        assert_equal("//#{client}/#{fname}", md.your_name, "Unexpected Your name: #{md.your_name}")
        assert_equal("//depot/#{fname}#2", md.their_name, "Unexpected Their name: #{md.their_name}")
        assert_equal("//depot/#{fname}#1", md.base_name, "Unexpected Base name: #{md.base_name}")
        assert_equal("at", md.merge_hint, "Unexpected merge hint: #{md.merge_hint}")
        "ay"
      end
      change = p4.fetch_change
      assert_kind_of(P4::Spec, change, "Change form is not a P4::Spec")
      change._description = "Third resolve submit"
      assert_equal("Third resolve submit", change._description,
                   "Change description not set properly")
      assert_submit("Failed to add file", change)
      assert_equal(0, p4.run_opened.length, 'Unexpected number of open files')

      #	Test to check that exceptions cause the resolve to stop at
      #	the point that the exception happened.
      assert_nothing_raised("Problem scheduling resolve for #{fname}") do
        p4.run_sync(fname + "#1")
        p4.run_edit(fname)
        p4.run_sync(fname + "#2")
        p4.run_edit(fname)
        p4.run_sync(fname)
      end

      resolve_output = p4.run_resolve('-n')

      assert_equal(2, resolve_output.length, "Unexpected number of resolves scheduled")
      assert_raise(RuntimeError) do
        count = 0
        p4.run_resolve do
        |md|
          raise RuntimeError, "Force an exception during a resolve." unless count > 0
          count += 1
          "at"
        end
      end
      assert_equal(2, p4.run_resolve("-n").length, "Unexpected number of resolves scheduled")
      p4.run_revert('//...')

      #
      # ACTION RESOLVE TEST
      #

      if (p4.server_level >= 31)

        # Schedule a branch resolve
        assert_nothing_raised("Problem scheduling branch resolve from 'foo' to 'bar'") do
          p4.run_integ("-Rb", '//depot/test_resolve/foo', '//depot/test_resolve/bar')
        end

        assert_equal(1, p4.run_resolve("-n").length, "Unexpected number of resolves scheduled")
        p4.run_resolve do
        |md|
          if (md.action_resolve?)
            assert_kind_of(P4::MergeData, md, "Merge data wasn't a P4::MergeData object")
            assert_nil(md.your_name, "Unexpected Your name: #{md.your_name}")
            assert_nil(md.their_name, "Unexpected Their name: #{md.their_name}")
            assert_nil(md.base_name, "Unexpected Base name: #{md.base_name}")

            info = md.info.shift
            assert_equal("//depot/test_resolve/foo", info['fromFile'], "Unexpected fromFile in info: #{info['fromFile']}")
            assert_equal("branch", info['resolveType'], "Unexpected resolveType in info: #{info['resolveType']}")

            assert_equal("ignore", md.yours_action, "Unexpected yours_action: #{md.yours_action}")
            assert_equal("branch", md.their_action, "Unexpected their_action: #{md.their_action}")
            assert_nil(md.merge_action, "Unexpected merge_action: #{md.merge_action}")
            assert_equal("Branch resolve", md.action_type, "Unexpected type: #{md.action_type}")
            assert_equal("at", md.merge_hint, "Unexpected merge_hint: #{md.merge_hint}")
            md.merge_hint
          elsif (md.content_resolve?)
            assert(false, "Unexpected content resolve scheduled")
          else
            assert(false, "Unknown resolve type scheduled");
          end
        end

        change = p4.fetch_change
        assert_kind_of(P4::Spec, change, "Change form is not a P4::Spec")
        change._description = "Fourth resolve submit"
        assert_equal("Fourth resolve submit", change._description, "Change description not set properly")
        assert_submit("Failed to add file", change)
        assert_equal(0, p4.run_opened.length, "Unexpected number of open files")

        # Schedule a content and filetype resolve
        p4.run_edit("-t+x", fname)
        File.open(fname, "a") { |fd| fd.puts("Third Line.") }
        p4.run_edit("-t+w", bname)
        assert_equal(2, p4.run_opened.length, "Unexpected number of open files")

        change = p4.fetch_change
        assert_kind_of(P4::Spec, change, "Change form is not a P4::Spec")
        change._description = "Fifth resolve submit"
        assert_equal("Fifth resolve submit", change._description, "Change description not set properly")
        assert_submit("Failed to add file", change)
        assert_equal(0, p4.run_opened.length, "Unexpected number of open files")

        assert_nothing_raised("Problem scheduling branching resolve from 'foo' to 'bar'") do
          source = "//depot/" + fname
          target = "//depot/" + bname
          #	Force integration with 3rd generation integration engine
          p4.run_integ("-3", source, target)
        end

        assert_equal(2, p4.run_resolve("-n").length, "Unexpected number of resolves scheduled")
        p4.run_resolve do
        |md|
          if (md.action_resolve?)
            assert_kind_of(P4::MergeData, md, "Merge data wasn't a P4::MergeData object")
            assert_nil(md.your_name, "Unexpected Your name: #{md.your_name}")
            assert_nil(md.their_name, "Unexpected Their name: #{md.their_name}")
            assert_nil(md.base_name, "Unexpected Base name: #{md.base_name}")

            info = md.info.shift
            assert_equal("//depot/test_resolve/foo", info['fromFile'], "Unexpected fromFile in info: #{info['fromFile']}")
            assert_equal("filetype", info['resolveType'], "Unexpected resolveType in info: #{info['resolveType']}")

            assert_equal("(text+w)", md.yours_action, "Unexpected yours_action: #{md.yours_action}")
            assert_equal("(text+x)", md.their_action, "Unexpected their_action: #{md.their_action}")
            assert_include(["(text+wx)", "(text+Dwx)"], md.merge_action, "Unexpected merge_action: #{md.merge_action}")
            assert_equal("Filetype resolve", md.action_type, "Unexpected type: #{md.action_type}")
            assert_equal("am", md.merge_hint, "Unexpected merge_hint: #{md.merge_hint}")
            md.merge_hint
          elsif (md.content_resolve?)
            client = p4.client
            assert_kind_of(P4::MergeData, md, "Merge data wasn't a P4::MergeData object")
            assert_equal("//#{client}/#{bname}", md.your_name, "Unexpected Your name: #{md.your_name}")
            assert_equal("//depot/#{fname}#4", md.their_name, "Unexpected Their name: #{md.their_name}")
            assert_equal("//depot/#{fname}#3", md.base_name, "Unexpected Base name: #{md.base_name}")
            assert_equal("at", md.merge_hint, "Unexpected merge_hint: #{md.merge_hint}")

            assert_kind_of(Array, md.info, "Resolve information wasn't an array.")
            assert_equal(2, md.info.length, "Unexpected resolve information: #{md.info.inspect}")
            assert_nil(md.yours_action, "Unexpected yours_action: #{md.yours_action}")
            assert_nil(md.their_action, "Unexpected their_action: #{md.their_action}")
            assert_nil(md.merge_action, "Unexpected merge_action: #{md.merge_action}")
            assert_nil(md.action_type, "Unexpected type: #{md.action_type}")
            md.merge_hint
          else
            assert(false, "Unknown resolve type scheduled");
          end
        end
        change = p4.fetch_change
        assert_kind_of(P4::Spec, change, "Change form is not a P4::Spec")
        change._description = "Sixth resolve submit"
        assert_equal("Sixth resolve submit", change._description, "Change description not set properly")
        assert_submit("Failed to add file", change)
        assert_equal(0, p4.run_opened.length, "Unexpected number of open files")
      end
      #
      #	Test binary resolves
      #
      srcbin = "src.bin"
      tgtbin = "tgt.bin"
      srcname = File.join(test_dir, srcbin)
      tgtname = File.join(test_dir, tgtbin)

      File.open(srcname, 'w') { |fd| fd.puts("First line in binary file!") }
      p4.run_add("-t", "binary", srcname)

      change = p4.fetch_change
      assert_kind_of(P4::Spec, change, "Change form is not a P4::Spec")
      change._description = "First binary resolve submit"
      assert_equal("First binary resolve submit", change._description, "Change description not set properly")
      assert_submit("Failed to add file", change)
      assert_equal(0, p4.run_opened.length, "Unexpected number of open files")

      # Branch
      assert_nothing_raised("Problem branching from 'src.bin' to 'tgt.bin'") do
        p4.run_integ('//depot/test_resolve/src.bin', '//depot/test_resolve/tgt.bin')
      end

      change = p4.fetch_change
      assert(change.kind_of?(P4::Spec), "Change form is not a P4::Spec")
      change._description = "Second binary resolve submit"
      assert(change._description == "Second binary resolve submit", "Change description not set properly")
      assert_submit("Failed to add file", change)
      assert_equal(0, p4.run_opened.length, "Unexpected number of open files")

      #	Edit
      p4.run_edit("-t", "+x", srcname)
      File.open(srcname, 'a') { |fd| fd.puts("Second line in binary file!") }
      assert_equal(1, p4.run_opened.length, "Unexpected number of open files")

      change = p4.fetch_change
      assert_kind_of(P4::Spec, change, "Change form is not a P4::Spec")
      change._description = "Third binary resolve submit"
      assert_equal("Third binary resolve submit", change._description, "Change description not set properly")
      assert_submit("Failed to add file", change)
      assert_equal(0, p4.run_opened.length, "Unexpected number of open files")

      #	Integrate
      assert_nothing_raised("Problem integrating from 'src.bin' to 'tgt.bin'") do
        if (p4.server_level >= 31)
          p4.run_integ('-3', '//depot/test_resolve/src.bin', '//depot/test_resolve/tgt.bin')
        else
          p4.run_integ('//depot/test_resolve/src.bin', '//depot/test_resolve/tgt.bin')
        end
      end
      assert_equal(1, p4.run_opened.length, "Unexpected number of open files")
      if (p4.server_level >= 31)
        assert_equal(2, p4.run_resolve("-n").length, "Unexpected number of resolves scheduled")
      else
        assert_equal(1, p4.run_resolve("-n").length, "Unexpected number of resolves scheduled")
      end
      p4.run_resolve do
      |md|
        if (md.action_resolve?)
          assert_kind_of(P4::MergeData, md, "Merge data wasn't a P4::MergeData object")
          assert_nil(md.your_name, "Unexpected Your name: #{md.your_name}")
          assert_nil(md.their_name, "Unexpected Their name: #{md.their_name}")
          assert_nil(md.base_name, "Unexpected Base name: #{md.base_name}")

          info = md.info.shift
          assert_equal("//depot/test_resolve/src.bin", info['fromFile'], "Unexpected fromFile in info: #{info['fromFile']}")
          assert_equal("filetype", info['resolveType'], "Unexpected resolveType in info: #{info['resolveType']}")

          assert_equal("(binary)", md.yours_action, "Unexpected yours_action: #{md.yours_action}")
          assert_equal("(binary+x)", md.their_action, "Unexpected their_action: #{md.their_action}")
          assert_nil(md.merge_action, "Unexpected merge_action: #{md.merge_action}")
          assert_equal("Filetype resolve", md.action_type, "Unexpected type: #{md.action_type}")
          assert_equal("at", md.merge_hint, "Unexpected merge_hint: #{md.merge_hint}")
          md.merge_hint
        elsif (md.content_resolve?)
          assert_kind_of(P4::MergeData, md, "Merge data wasn't a P4::MergeData object")
          assert_nil(md.base_name, "Unexpected Base name: #{md.base_name}")
          assert_nil(md.your_name, "Unexpected Your name: #{md.your_name}")
          assert_nil(md.their_name, "Unexpected Their name: #{md.their_name}")
          assert_nil(md.base_path, "Unexpected base_path: #{md.base_path}")
          assert_equal(File.expand_path(tgtname), md.your_path.tr("\\", "/"), "Unexpected your_path: #{md.your_path}")
          assert(md.their_path, "their_path not set correctly")
          assert_equal("at", md.merge_hint, "Unexpected merge_hint: #{md.merge_hint}")

          assert_kind_of(Array, md.info, "Resolve information wasn't an array.")
          assert_equal(2, md.info.length, "Unexpected resolve information: #{md.info.inspect}")
          assert_nil(md.yours_action, "Unexpected yours_action: #{md.yours_action}")
          assert_nil(md.their_action, "Unexpected their_action: #{md.their_action}")
          assert_nil(md.merge_action, "Unexpected merge_action: #{md.merge_action}")
          assert_nil(md.action_type, "Unexpected type: #{md.action_type}")
          md.merge_hint
        else
          assert(false, "Unknown resolve type scheduled");
        end
      end
    ensure
      p4.run_revert('//...') unless (p4.run_opened.empty?)
      p4.disconnect
    end
  end

  def test_merge_data_info_survives_garbage_collection
    assert(p4.connect, "Failed to connect to Perforce server")
    assert(create_client, "Failed to create test workspace")

    begin
      test_dir = "test_resolve_gc"
      Dir.mkdir(test_dir)
      fname = File.join(test_dir, "foo")

      File.open(fname, 'w') { |fd| fd.puts("First Line!") }
      p4.run_add(fname)
      p4.run_submit("-d", "First resolve GC submit")
      p4.run_edit(fname)
      File.open(fname, "a") { |fd| fd.puts("Second Line.") }
      p4.run_submit("-d", "Second resolve GC submit")

      p4.run_sync(fname + "#1")
      p4.run_edit(fname)
      p4.run_sync(fname)

      info = nil
      marked = nil
      p4.run_resolve do |md|
        info = md.info
        marked = ObjectSpace.reachable_objects_from(md).any? { |o| o.equal?(info) }
        "ay"
      end

      assert(marked, "MergeData does not keep its info array alive for the garbage collector")
      assert_kind_of(Array, info, "Merge info wasn't an Array")
      assert_equal(2, info.length, "Unexpected merge info: #{info.inspect}")
      assert_equal("//depot/#{fname}", info[0]['fromFile'], "Unexpected fromFile in info")
      assert_equal("content", info[0]['resolveType'], "Unexpected resolveType in info")
      assert_match(/^Diff chunks:/, info[1], "Unexpected diff summary in info")
    ensure
      p4.run_revert('//...') unless (p4.run_opened.empty?)
      p4.disconnect
    end
  end

  def test_action_merge_data_is_invalidated_after_resolve
    assert(p4.connect, "Failed to connect to Perforce server")
    assert(create_client, "Failed to create test workspace")

    begin
      test_dir = "test_resolve_stash"
      Dir.mkdir(test_dir)
      fname = File.join(test_dir, "foo")

      File.open(fname, 'w') { |fd| fd.puts("First Line!") }
      p4.run_add(fname)
      p4.run_submit("-d", "Action resolve stash submit")
      p4.run_integ("-Rb", "//depot/#{test_dir}/foo", "//depot/#{test_dir}/bar")

      stash = nil
      p4.run_resolve do |md|
        stash = md if md.action_resolve?
        md.merge_hint
      end

      assert_kind_of(P4::MergeData, stash, "No action resolve was offered")
      assert_equal(false, stash.action_resolve?, "Action MergeData still live after the resolve")
      assert_nil(stash.merge_action, "Unexpected merge_action after the resolve")
      assert_nil(stash.yours_action, "Unexpected yours_action after the resolve")
      assert_nil(stash.their_action, "Unexpected their_action after the resolve")
      assert_nil(stash.action_type, "Unexpected action_type after the resolve")
      assert_kind_of(String, stash.to_s, "MergeData#to_s failed after the resolve")
      assert_equal("//depot/#{fname}", stash.info[0]['fromFile'], "Unexpected fromFile in info")
    ensure
      p4.run_revert('//...') unless (p4.run_opened.empty?)
      p4.disconnect
    end
  end

  def test_action_merge_data_is_invalidated_when_block_raises
    assert(p4.connect, "Failed to connect to Perforce server")
    assert(create_client, "Failed to create test workspace")

    begin
      test_dir = "test_resolve_stash_raise"
      Dir.mkdir(test_dir)
      fname = File.join(test_dir, "foo")

      File.open(fname, 'w') { |fd| fd.puts("First Line!") }
      p4.run_add(fname)
      p4.run_submit("-d", "Action resolve stash raise submit")
      p4.run_integ("-Rb", "//depot/#{test_dir}/foo", "//depot/#{test_dir}/bar")

      stash = nil
      assert_raise(RuntimeError) do
        p4.run_resolve do |md|
          stash = md if md.action_resolve?
          raise RuntimeError, "Abort the action resolve"
        end
      end

      assert_kind_of(P4::MergeData, stash, "No action resolve was offered")
      assert_equal(false, stash.action_resolve?, "Action MergeData still live after the aborted resolve")
      assert_nil(stash.merge_action, "Unexpected merge_action after the aborted resolve")
      assert_kind_of(String, stash.to_s, "MergeData#to_s failed after the aborted resolve")
      assert_equal(1, p4.run_resolve("-n").length, "Aborted action resolve was not left pending")
    ensure
      p4.run_revert('//...') unless (p4.run_opened.empty?)
      p4.disconnect
    end
  end

  def test_run_merge_returns_false_when_the_merge_tool_fails
    api = P4::P4API_VERSION.split( '.' )[ 0, 2 ].collect { |v| v.to_i }
    if windows_test? && ( api <=> [ 2026, 2 ] ) < 0
      puts "Skipping test, merge tool exit codes need P4API 2026.2 on Windows"
      return
    end
    assert(p4.connect, "Failed to connect to Perforce server")
    assert(create_client, "Failed to create test workspace")

    saved_merge = ENV['P4MERGE']
    begin
      test_dir = "test_resolve_merge_tool"
      Dir.mkdir(test_dir)
      fname = File.join(test_dir, "foo")

      File.open(fname, 'w') { |fd| fd.puts("First Line!") }
      p4.run_add(fname)
      p4.run_submit("-d", "First merge tool submit")
      p4.run_edit(fname)
      File.open(fname, "a") { |fd| fd.puts("Second Line.") }
      p4.run_submit("-d", "Second merge tool submit")

      p4.run_sync(fname + "#1")
      p4.run_edit(fname)
      File.open(fname, "a") { |fd| fd.puts("Different Line.") }
      p4.run_sync(fname)

      if windows_test?
        tool = File.expand_path(File.join(test_dir, "failing_merge.bat"))
        File.open(tool, 'w') { |fd| fd.puts("@exit /b 1") }
      else
        tool = File.expand_path(File.join(test_dir, "failing_merge.sh"))
        File.open(tool, 'w') { |fd| fd.puts("#!/bin/sh", "exit 1") }
        File.chmod(0755, tool)
      end
      ENV['P4MERGE'] = tool

      merged = nil
      p4.run_resolve do |md|
        merged = md.run_merge
        "at"
      end

      assert_equal(false, merged, "run_merge did not report the failing merge tool")
    ensure
      ENV['P4MERGE'] = saved_merge
      p4.run_revert('//...') unless (p4.run_opened.empty?)
      p4.disconnect
    end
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

  def test_resolve_non_string_reply_raises
    with_test_server do
    |p4|
      schedule_content_resolve(p4, "non_string_reply")
      [nil, :at, 1].each do
      |reply|
        assert_raise(TypeError, "Resolve reply #{reply.inspect} was accepted") do
          p4.run_resolve { |md| reply }
        end
        scheduled = p4.run_resolve("-n")
        assert_kind_of(Array, scheduled,
                       "The P4 object no longer runs commands after a #{reply.inspect} reply")
        assert_equal(1, scheduled.length, "The failed resolve did not leave the file to resolve")
      end
      p4.run_resolve { |md| "at" }
      pending = nil
      p4.at_exception_level(P4::RAISE_ERRORS) { pending = p4.run_resolve("-n") }
      assert_equal([], pending, "The resolve did not complete after the failed replies")
    end
  end

  def test_action_resolve_non_string_reply_raises
    with_test_server do
    |p4|
      source = File.join(client_root, "action_source.txt")
      target = File.join(client_root, "action_target.txt")
      File.open(source, "w") { |fd| fd.puts("base") }
      p4.run_add(source)
      p4.run_submit("-d", "Add action_source")
      p4.run_integrate(source, target)
      p4.run_submit("-d", "Branch action_target")
      p4.run_edit("-t", "text+x", source)
      p4.run_submit("-d", "Change the type of action_source")
      p4.run_integrate(source, target)
      before = p4.run_resolve("-n").length
      assert(before > 0, "No resolve was scheduled")
      [nil, :at].each do
      |reply|
        assert_raise(TypeError, "Action resolve reply #{reply.inspect} was accepted") do
          p4.run_resolve("-At") { |md| reply }
        end
        scheduled = p4.run_resolve("-n")
        assert_kind_of(Array, scheduled,
                       "The P4 object no longer runs commands after a #{reply.inspect} reply")
        assert_equal(before, scheduled.length, "The failed resolve did not leave the files to resolve")
      end
      p4.run_resolve("-At") { |md| "at" }
      remaining = nil
      p4.at_exception_level(P4::RAISE_ERRORS) { remaining = p4.run_resolve("-n") }
      assert_equal(before - 1, remaining.length, "The action resolve did not complete after the failed replies")
    end
  end

  def test_resolve_invalid_reply_warning_can_raise
    omit("Warning.warn is already overridden") if Warning.singleton_class.method_defined?(:warn, false)
    verbose = $VERBOSE
    with_test_server do
    |p4|
      schedule_content_resolve(p4, "invalid_reply")
      $VERBOSE = false
      Warning.define_singleton_method(:warn) { |*args, **opts| raise ArgumentError, "warning raised" }
      begin
        error = assert_raise(ArgumentError) { p4.run_resolve { |md| "not-a-reply" } }
      ensure
        Warning.singleton_class.send(:remove_method, :warn)
        $VERBOSE = verbose
      end
      assert_equal("warning raised", error.message)
      scheduled = p4.run_resolve("-n")
      assert_kind_of(Array, scheduled,
                     "The P4 object no longer runs commands after the warning raised")
      assert_equal(1, scheduled.length, "The failed resolve did not leave the file to resolve")
    end
  end

  def schedule_content_resolve(p4, name)
    fname = File.join(client_root, "#{name}.txt")
    File.open(fname, "w") { |fd| fd.puts("base") }
    p4.run_add(fname)
    p4.run_submit("-d", "Add #{name}")
    p4.run_edit(fname)
    File.open(fname, "w") { |fd| fd.puts("theirs") }
    p4.run_submit("-d", "Edit #{name}")
    p4.run_sync("#{fname}#1")
    p4.run_edit(fname)
    File.open(fname, "w") { |fd| fd.puts("yours") }
    p4.run_sync(fname)
    assert_equal(1, p4.run_resolve("-n").length, "No resolve was scheduled for #{name}")
  end

  #
  # Local method to help ensure submits are working
  #
  def assert_submit(msg, *args)
    assert_block(msg) do
      begin
        result = @p4.run_submit(args)
        if (result[-1].has_key?('submittedChange'))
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
