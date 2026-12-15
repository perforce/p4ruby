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

class TC_Attributes < Test::Unit::TestCase

  include P4RubyTest

  PLACEHOLDER_SERVER_LEVEL = 63
  PLACEHOLDER_API_LEVEL    = 101
  PLACEHOLDER_P4API        = "2026.2"

  def name
    "Test large attribute placeholders"
  end

  def submit_file_with_large_attribute
    assert( create_client, "Failed to create client workspace" )
    File.open( "attr_file.txt", "w" ) do
      |f|
      f.puts( "content" )
    end
    p4.run_add( "attr_file.txt" )
    change = p4.run_submit( "-d", "File with a large attribute" ).last[ "submittedChange" ]
    value = "A" * 2048
    p4.run_attribute( "-f", "-n", "big", "-v", value, "//depot/attr_file.txt" )
    return change, value
  end

  def test_fstat_large_attribute_at_default_api_level
    puts "28 - Large attribute placeholder test"
    assert( p4.connect, "Failed to connect to Perforce server" )
    if( P4::P4API_VERSION >= PLACEHOLDER_P4API )
      assert_operator( p4.api_level, :>=, PLACEHOLDER_API_LEVEL,
                       "The default api_level is below the P4API client level" )
    end
    _change, value = submit_file_with_large_attribute
    shown = p4.run_fstat( "-Oa", "//depot/attr_file.txt" ).first[ "attr-big" ]
    if( p4.server_level >= PLACEHOLDER_SERVER_LEVEL &&
        p4.api_level >= PLACEHOLDER_API_LEVEL )
      assert_not_equal( value, shown,
                        "A large attribute was not replaced by a placeholder" )
      assert( shown.include?( "2048" ),
              "The placeholder does not give the attribute size: #{shown}" )
    else
      assert_equal( value, shown, "The large attribute value was not returned" )
    end
  end

  def test_fstat_large_attribute_at_api_level_100
    assert( p4.connect, "Failed to connect to Perforce server" )
    _change, value = submit_file_with_large_attribute
    p4.disconnect
    p4.api_level = 100
    assert( p4.connect, "Failed to reconnect to Perforce server" )
    shown = p4.run_fstat( "-Oa", "//depot/attr_file.txt" ).first[ "attr-big" ]
    assert_equal( value, shown,
                  "api_level 100 did not return the full attribute value" )
  end

  def test_print_large_attribute
    assert( p4.connect, "Failed to connect to Perforce server" )
    _change, value = submit_file_with_large_attribute
    result = p4.run_print( "-T", "big", "//depot/attr_file.txt" )
    assert_equal( value, result[ 1 ],
                  "print -T did not return the full attribute value" )
  end

  def test_describe_large_change_attribute
    assert( p4.connect, "Failed to connect to Perforce server" )
    if( p4.server_level < PLACEHOLDER_SERVER_LEVEL )
      puts "Skipping test, change attributes need a 2026.2 server"
      return
    end
    change, _value = submit_file_with_large_attribute
    value = "B" * 2048
    p4.run_attribute( "-c", change, "-f", "-n", "big", "-v", value )
    if( p4.api_level >= PLACEHOLDER_API_LEVEL )
      shown = p4.run_describe( "-s", "-A", change ).first[ "attr-big" ]
      assert_not_equal( value, shown,
                        "describe -A showed a large change attribute in full" )
      assert( shown.include?( "2048" ),
              "The placeholder does not give the attribute size: #{shown}" )
    end
    result = p4.run_print( "-T", "big", "-c", change )
    assert_equal( value, result[ 1 ],
                  "print -T -c did not return the full change attribute value" )
  end

end
