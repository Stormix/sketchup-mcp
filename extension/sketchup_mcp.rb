# frozen_string_literal: true

require 'sketchup.rb'
require 'extensions.rb'

module SketchupMCP
  unless file_loaded?(__FILE__)
    extension = SketchupExtension.new('SketchUp MCP', 'sketchup_mcp/main')
    extension.description = 'Authenticated local connection to the SketchUp MCP desktop server.'
    extension.version = '0.2.0'
    extension.creator = 'SketchUp MCP'
    Sketchup.register_extension(extension, true)
    file_loaded(__FILE__)
  end
end
