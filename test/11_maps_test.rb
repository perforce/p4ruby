# vim:ts=2:sw=2:et:
#-------------------------------------------------------------------------------
# Copyright (c) 1997-2008, Perforce Software, Inc.  All rights reserved.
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

class TC_Maps < Test::Unit::TestCase

  include P4RubyTest

  def name
    "Test mapping routines"
  end

  def test_maps
    puts "11 - Maps test"
    client_map = P4::Map.new
    assert( client_map.class == P4::Map )
    assert( client_map.empty? )

    client_map.insert( "//depot/main/...", "//ws/main/..." )
    assert_equal( client_map.count, 1 )
    assert( !client_map.empty? )
    client_map.insert( "//depot/live/...", "//ws/live/..." )
    assert_equal( client_map.count, 2 )
    client_map.insert( "//depot/bad/...", "//ws/live/bad/..." )
    assert_equal( client_map.count, 4 )

    # Basic translation
    p = client_map.translate( "//depot/main/foo/bar" )
    assert_equal( p, "//ws/main/foo/bar" )
    p = client_map.translate( "//ws/main/foo/bar", false )
    assert_equal( p, "//depot/main/foo/bar" )


    # Map joining. Create another map, and join it to the first
    ws_map = P4::Map.new( [ "//ws/... /home/user/ws/..." ] )
    assert( !ws_map.empty? )

    root_map = P4::Map.join( client_map, ws_map )
    assert( !root_map.empty? )

    # Now translate a depot path to a local path
    p = root_map.translate( "//depot/main/foo/bar" )
    assert_equal( "/home/user/ws/main/foo/bar", p )

    # Now reverse the mappings and try again
    root_map = root_map.reverse
    p = root_map.translate( "/home/user/ws/main/foo/bar" )
    assert_equal( "//depot/main/foo/bar", p )

    # Check space handling in mappings. Insert using both methods. With,
    # and without quotes.
    space_map = P4::Map.new
    space_map.insert( '"//depot/space dir1/..." "//ws/space 1/..."' )
    space_map.insert( '"//depot/space dir2/..."', '"//ws/space 2/..."')
    space_map.insert( '//depot/space dir3/...', '//ws/space 3/...')

    # Test the results using translation.
    p = space_map.translate( "//depot/space dir1/foo" )
    assert_equal( p, "//ws/space 1/foo" )

    p = space_map.translate( "//depot/space dir2/foo" )
    assert_equal( p, "//ws/space 2/foo" )

    p = space_map.translate( "//depot/space dir3/foo" )
    assert_equal( p, "//ws/space 3/foo" )

  end

  def test_map_case_sensitive
    map = P4::Map.new
    map.set_case_sensitivity( false )
    map.set_case_sensitivity( true )
    map.insert( "//Depot/... //Client/..." )
    assert_equal( "//Client/File.txt", map.translate( "//Depot/File.txt" ) )
    assert_nil( map.translate( "//depot/File.txt" ) )
  end

  def test_map_case_insensitive
    map = P4::Map.new
    map.set_case_sensitivity( true )
    map.set_case_sensitivity( false )
    map.insert( "//Depot/... //Client/..." )
    assert_equal( "//Client/File.txt", map.translate( "//Depot/File.txt" ) )
    assert_equal( "//Client/File.txt", map.translate( "//depot/File.txt" ) )
  end

  def test_map_case_sensitivity_takes_only_true_or_false
    map = P4::Map.new
    [ nil, 0, 1, "yes" ].each do |value|
      assert_raise( TypeError ) { map.set_case_sensitivity( value ) }
    end
    assert_same( map, map.set_case_sensitivity( true ) )
    assert_same( map, map.set_case_sensitivity( false ) )
  end

  def test_map_case_sensitivity_unset_follows_platform_default
    map = P4::Map.new( [ "//Depot/... //Client/..." ] )
    default = map.translate( "//depot/File.txt" ).nil?
    assert_equal( default, map.reverse.translate( "//client/File.txt" ).nil? )
    b = P4::Map.new( [ "//Client/... /Workspace/..." ] )
    rev = P4::Map.join( map, b ).reverse
    assert_equal( default, rev.translate( "/workspace/File.txt" ).nil? )
  end

  def test_map_case_sensitivity_after_insert
    [ true, false ].each do |sensitive|
      map = P4::Map.new( [ "//Depot/... //Client/..." ] )
      map.set_case_sensitivity( !sensitive )
      map.set_case_sensitivity( sensitive )
      assert_equal( "//Client/File.txt", map.translate( "//Depot/File.txt" ) )
      assert_equal( sensitive ? nil : "//Client/File.txt",
                    map.translate( "//depot/File.txt" ) )
    end
  end

  def test_map_reverse_keeps_case_sensitivity
    [ true, false ].each do |sensitive|
      map = P4::Map.new
      map.set_case_sensitivity( !sensitive )
      map.set_case_sensitivity( sensitive )
      map.insert( "//Depot/... //Client/..." )
      rev = map.reverse
      assert_equal( "//Depot/File.txt", rev.translate( "//Client/File.txt" ) )
      assert_equal( sensitive ? nil : "//Depot/File.txt",
                    rev.translate( "//client/File.txt" ) )
    end
  end

  def test_map_join_keeps_case_sensitivity
    [ true, false ].each do |sensitive|
      a = P4::Map.new
      a.set_case_sensitivity( !sensitive )
      a.set_case_sensitivity( sensitive )
      a.insert( "//Depot/... //Client/..." )
      b = P4::Map.new
      b.set_case_sensitivity( !sensitive )
      b.set_case_sensitivity( sensitive )
      b.insert( "//Client/... /Workspace/..." )
      join = P4::Map.join( a, b )
      assert_equal( "/Workspace/File.txt", join.translate( "//Depot/File.txt" ) )
      assert_equal( sensitive ? nil : "/Workspace/File.txt",
                    join.translate( "//depot/File.txt" ) )
      join.insert( "//Other/... /Other/..." )
      assert_equal( "/Other/File.txt", join.translate( "//Other/File.txt" ) )
      assert_equal( sensitive ? nil : "/Other/File.txt",
                    join.translate( "//other/File.txt" ) )
      rev = join.reverse
      assert_equal( "//Depot/File.txt", rev.translate( "/Workspace/File.txt" ) )
      assert_equal( sensitive ? nil : "//Depot/File.txt",
                    rev.translate( "/workspace/File.txt" ) )
    end
  end

  def test_map_join_follows_left_map_case_sensitivity
    [ true, false ].each do |sensitive|
      a = P4::Map.new
      a.set_case_sensitivity( !sensitive )
      a.set_case_sensitivity( sensitive )
      a.insert( "//Depot/... //Client/..." )
      b = P4::Map.new( [ "//Client/... /Workspace/..." ] )
      rev = P4::Map.join( a, b ).reverse
      assert_equal( "//Depot/File.txt", rev.translate( "/Workspace/File.txt" ) )
      assert_equal( sensitive ? nil : "//Depot/File.txt",
                    rev.translate( "/workspace/File.txt" ) )
      b.set_case_sensitivity( !sensitive )
      join = P4::Map.join( a, b )
      assert_equal( sensitive ? nil : "/Workspace/File.txt",
                    join.translate( "//depot/File.txt" ) )
      rev = join.reverse
      assert_equal( sensitive ? nil : "//Depot/File.txt",
                    rev.translate( "/workspace/File.txt" ) )
    end
  end

  def test_map_join_rejects_non_map_arguments
    map = P4::Map.new( [ "//depot/... //ws/..." ] )
    [ [ P4.new, map ], [ map, P4.new ] ].each do
      |left, right|
      assert_raise( TypeError ) { P4::Map.join( left, right ) }
    end
  end
end
