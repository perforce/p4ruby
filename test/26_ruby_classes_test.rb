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

#
# Server-free unit tests for the pure-Ruby helper/data classes and
# method_missing paths in lib/P4.rb.
#
# Unlike every other file in test/, this one is a plain Test::Unit::TestCase
# that does NOT include P4RubyTest: it never connects to or spawns a p4d.
# Every assertion operates on freshly constructed objects (plus an unconnected
# P4 instance for inspect/at_exception_level/method_missing). Keeping it
# separate means it does not needlessly start a server and cannot be broken
# by server/harness issues.
#
require 'P4'
require 'test/unit'

class TC_RubyClasses < Test::Unit::TestCase

  def name
    "Pure-Ruby classes (server-free)"
  end

  #
  # P4::MergeInfo -- five distinct strings, all five readers.
  #
  def test_merge_info
    mi = P4::MergeInfo.new( "base.txt", "yours.txt", "theirs.txt",
                            "merged.txt", "edit" )
    assert_equal( "base.txt",   mi.base )
    assert_equal( "yours.txt",  mi.yours )
    assert_equal( "theirs.txt", mi.theirs )
    assert_equal( "merged.txt", mi.merged )
    assert_equal( "edit",       mi.hint )
  end

  #
  # P4::DepotFile / Revision / Integration
  #
  def test_depotfile_new_revision
    df = P4::DepotFile.new( "//depot/foo" )
    assert_equal( "//depot/foo", df.depot_file )
    assert_equal( [], df.revisions )

    r = df.new_revision
    assert_instance_of( P4::Revision, r )
    assert_equal( "//depot/foo", r.depot_file )

    # each_revision must yield exactly the one revision we created
    count = 0
    df.each_revision do |rev|
      count += 1
      assert_same( r, rev )
    end
    assert_equal( 1, count )
  end

  def test_revision_set_attribute_coercion
    df = P4::DepotFile.new( "//depot/bar" )
    r  = df.new_revision

    # rev / change / filesize -> Integer via to_i
    r.set_attribute( "rev", "7" )
    assert_instance_of( Integer, r.rev )
    assert_equal( 7, r.rev )

    r.set_attribute( "change", "42" )
    assert_instance_of( Integer, r.change )
    assert_equal( 42, r.change )

    r.set_attribute( "filesize", "1024" )
    assert_instance_of( Integer, r.filesize )
    assert_equal( 1024, r.filesize )

    # time -> Time via Time.at
    r.set_attribute( "time", "0" )
    assert_instance_of( Time, r.time )
    assert_equal( Time.at( 0 ), r.time )

    # everything else passes through unchanged
    r.set_attribute( "action", "edit" )
    assert_equal( "edit", r.action )
    assert_instance_of( String, r.action )
  end

  def test_revision_method_missing_accessors
    df = P4::DepotFile.new( "//depot/baz" )
    r  = df.new_revision

    # generic getter / setter via method_missing
    r.digest = "ABC123"
    assert_equal( "ABC123", r.digest )

    # explicit type / type=
    r.type = "text"
    assert_equal( "text", r.type )
  end

  def test_revision_setter_no_arg_raises
    df = P4::DepotFile.new( "//depot/qux" )
    r  = df.new_revision
    # A setter invoked with no argument hits the a.length == 0 guard in
    # Revision#method_missing (lib/P4.rb:648) and raises P4Exception.
    # NOTE: that guard's message reads "Method P4#foo= requires an argument"
    # -- a pre-existing lib/P4.rb bug, as it should read "P4::Revision#foo=".
    # We only assert the exception class here so the test does not lock in
    # the misleading message.
    assert_raise( P4Exception ) { r.send( :foo= ) }
  end

  def test_revision_integration_iterators
    df = P4::DepotFile.new( "//depot/quux" )
    r  = df.new_revision

    i = r.integration( "branch from", "//depot/src", 1, 3 )
    assert_instance_of( P4::Integration, i )
    assert_equal( "branch from", i.how )
    assert_equal( "//depot/src", i.file )
    assert_equal( 1, i.srev )
    assert_equal( 3, i.erev )

    # each_integration must yield exactly the one record
    icount = 0
    r.each_integration do |intg|
      icount += 1
      assert_same( i, intg )
    end
    assert_equal( 1, icount )
  end

  #
  # P4::Spec
  #
  def test_spec_mapped_assignment
    fields = { "client" => "Client",
               "owner"  => "Owner",
               "description" => "Description" }
    spec = P4::Spec.new( fields )

    # mapped []= : a lower-case key is stored under the mapped field name
    spec[ "client" ] = "myclient"
    assert_equal( "myclient", spec[ "Client" ] )

    # permitted_fields returns the *values* of the field map
    assert_equal( fields.values, spec.permitted_fields )
  end

  def test_spec_underscore_accessors
    fields = { "client" => "Client", "owner" => "Owner" }
    spec = P4::Spec.new( fields )

    # _field setter / getter via method_missing round-trips
    spec._owner = "bob"
    assert_equal( "bob", spec._owner )
    assert_equal( "bob", spec[ "Owner" ] )
  end

  def test_spec_invalid_field_assignment_raises
    spec = P4::Spec.new( { "client" => "Client" } )
    assert_raise( P4Exception ) { spec[ "NoSuchField" ] = "x" }
  end

  def test_spec_unknown_underscore_field_raises
    spec = P4::Spec.new( { "client" => "Client" } )
    # An unknown "_"-prefixed field falls through Spec#method_missing to the
    # final raise at lib/P4.rb:555. NOTE: that line interpolates $1, which is
    # nil on this path (no preceding regex match), so the message reads
    # "Invalid field: " with no name -- a pre-existing lib/P4.rb bug. The
    # P4Exception is still raised correctly, which is all we assert here.
    assert_raise( P4Exception ) { spec._nosuchfield }
  end

  #
  # A non-underscore method must raise a *plain* RuntimeError, not a
  # P4Exception. Because P4Exception < RuntimeError, assert_raise(RuntimeError)
  # alone would also pass if dispatch regressed into the "Invalid field"
  # branch -- so pin the exact class and message.
  #
  def test_spec_non_underscore_method_raises_runtime_error
    spec = P4::Spec.new( { "client" => "Client" } )
    e = assert_raise( RuntimeError ) { spec.bogus }
    assert_equal( RuntimeError, e.class )
    assert_match( /undefined method/, e.message )
  end

  #
  # Output handlers
  #
  def test_output_handler_returns_report
    h = P4::OutputHandler.new
    assert_equal( P4::REPORT, h.outputStat( {} ) )
    assert_equal( P4::REPORT, h.outputInfo( {} ) )
    assert_equal( P4::REPORT, h.outputText( "" ) )
    assert_equal( P4::REPORT, h.outputBinary( "" ) )
    assert_equal( P4::REPORT, h.outputMessage( "" ) )
  end

  def test_report_handler_returns_handled
    h = P4::ReportHandler.new
    assert_equal( P4::HANDLED, h.outputStat( {} ) )
    assert_equal( P4::HANDLED, h.outputInfo( {} ) )
    assert_equal( P4::HANDLED, h.outputText( "" ) )
    assert_equal( P4::HANDLED, h.outputBinary( "" ) )
    assert_equal( P4::HANDLED, h.outputMessage( "" ) )
  end

  #
  # P4::SSOHandler base implementation
  #
  def test_sso_handler_default_authorize
    h = P4::SSOHandler.new
    assert_equal( [ P4::SSO_SKIP, "" ], h.authorize( {}, 0 ) )
  end

  #
  # P4#inspect on an unconnected client
  #
  def test_inspect_unconnected
    p4 = P4.new
    assert_match( /\AP4:/,         p4.inspect )
    assert_match( /not connected/, p4.inspect )
  end

  #
  # P4#at_exception_level -- block path sets the level then restores it via
  # ensure; the no-block path returns self.
  #
  def test_at_exception_level
    p4 = P4.new
    p4.exception_level = P4::RAISE_ERRORS

    inside = nil
    ret = p4.at_exception_level( P4::RAISE_NONE ) do |x|
      inside = x.exception_level
    end
    assert_equal( P4::RAISE_NONE,   inside )            # set inside the block
    assert_equal( P4::RAISE_ERRORS, p4.exception_level ) # restored afterwards
    assert_same( p4, ret )

    # No block -> returns self, leaves the level untouched
    assert_same( p4, p4.at_exception_level( P4::RAISE_ALL ) )
    assert_equal( P4::RAISE_ERRORS, p4.exception_level )
  end

  #
  # P4#method_missing error paths -- all raise before touching a server.
  #
  def test_method_missing_save_requires_arg
    assert_raise( P4Exception ) { P4.new.save_client }
  end

  def test_method_missing_delete_requires_arg
    assert_raise( P4Exception ) { P4.new.delete_client }
  end

  # parse_* guards on `a.length != 1` (lib/P4.rb:198). We exercise the
  # zero-arg case explicitly (no argument passed), which is the "requires an
  # argument" scenario named here; the != 1 guard also covers the >1 case, but
  # that path is not what this test targets.
  def test_method_missing_parse_requires_arg
    assert_raise( P4Exception ) { P4.new.parse_client }   # zero args
  end

  # format_* guards on `a.length != 1` (lib/P4.rb:213). As above, we drive the
  # zero-arg "requires an argument" case explicitly.
  def test_method_missing_format_requires_arg
    assert_raise( P4Exception ) { P4.new.format_client }  # zero args
  end

  def test_method_missing_parse_forms_raises_no_method_error
    assert_raise( NoMethodError ) { P4.new.parse_forms }
  end

  #
  # An unknown method must hit method_missing's else branch (NameError).
  # Ruby's default for an unhandled method is NoMethodError, a NameError
  # subclass -- so a bare assert_raise(NameError) would pass even if the else
  # branch were deleted. Pin the message instead.
  #
  def test_method_missing_unknown_method_raises_name_error
    e = assert_raise( NameError ) { P4.new.no_such_method_at_all }
    assert_match( /No such method.*in class P4/, e.message )
  end

  def test_require_p4_loads_fiddle_only_without_rubyinstaller_on_windows
    load_path = $LOADED_FEATURES.grep( %r{/P4\.(rb|so|bundle)\z} ).collect do
      |f|
      File.dirname( f )
    end
    assert( ! load_path.empty?, "Cannot find the loaded P4Ruby files" )
    includes = load_path.uniq.collect { |dir| [ '-I', dir ] }.flatten
    code = "fiddle = -> { $LOADED_FEATURES.any? { |f| File.basename( f, '.*' ) == 'fiddle' } }; " \
           "before = fiddle.call; require 'P4'; print( !before && fiddle.call )"
    out = IO.popen( { 'RUBYOPT' => nil }, [ RbConfig.ruby, *includes, '-e', code ], &:read )
    assert_equal( ( Gem.win_platform? && !defined?( RubyInstaller::Runtime ) ).to_s, out )
  end
end
