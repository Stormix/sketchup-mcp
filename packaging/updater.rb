# frozen_string_literal: true

require 'digest'
require 'json'
require 'openssl'
require 'tmpdir'

# Installed next to the extension by the Windows installer. See docs/releasing.md.
module SketchupMCPUpdater
  RELEASE = 'https://github.com/stormixlabs/sketchup-mcp/releases/latest/download/'
  SETUP = 'SketchUp-MCP-Setup-Windows-x64.exe'
  KEY = '@UPDATE_KEY@'
  VERSION_FILE = File.join(ENV.fetch('LOCALAPPDATA'), 'Programs', 'SketchUpMCP', 'VERSION')
  TITLE = 'SketchUp MCP'
  DAY = 86_400

  class << self
    def check(manual: false)
      @manual ||= manual
      return if @busy || !File.file?(VERSION_FILE)

      @busy = true
      fetch("#{RELEASE}latest.json") { |body| offer(trusted(body)) }
    end

    private

    def trusted(body)
      listing = JSON.parse(body)
      key = OpenSSL::PKey.read(KEY.unpack1('m0'))
      return JSON.parse(listing['signed']) if key.verify(nil, listing['signature'].unpack1('m0'), listing['signed'])

      raise 'the update is not signed by SketchUp MCP'
    end

    def offer(release)
      version = release.fetch('version')
      installed = File.read(VERSION_FILE).strip
      if Gem::Version.new(version) <= Gem::Version.new(installed)
        return finish("SketchUp MCP #{installed} is up to date.")
      end
      return finish if !@manual && asked_today?(version)

      fetch(RELEASE + SETUP) { |body| install(version, release.fetch('sha256'), body) }
    end

    def install(version, sha256, body)
      raise 'the download is damaged' unless Digest::SHA256.hexdigest(body) == sha256

      Sketchup.write_default(TITLE, 'asked', "#{version} #{Time.now.to_i}")
      answer = UI.messagebox("SketchUp MCP #{version} is ready to install.\n\nSketchUp will close first and ask you to save your work. Update now?", MB_YESNO)
      return finish unless answer == IDYES

      @manual = true
      path = File.join(Dir.mktmpdir('sketchup-mcp-'), SETUP)
      File.binwrite(path, body)
      Process.detach(Process.spawn(path, '/SILENT', '/UPDATE=1'))
      finish
      Sketchup.quit
    end

    def asked_today?(version)
      last, time = Sketchup.read_default(TITLE, 'asked', '').split
      last == version && Time.now.to_i - time.to_i < DAY
    end

    # SketchUp drops a request that nothing references, so @request holds it.
    def fetch(url, hops = 5, &done)
      raise 'the download address is not valid' unless url.start_with?('https://') && hops.positive?

      @request = Sketchup::Http::Request.new(url, Sketchup::Http::GET)
      @request.start do |_, response|
        code = response&.status_code.to_i
        if code == 200
          done.call(response.body)
        elsif code.between?(300, 399)
          location = response.headers.find { |name, _| name.to_s.casecmp?('location') }
          fetch(location ? location.last : '', hops - 1, &done)
        else
          raise 'GitHub did not answer'
        end
      rescue StandardError => e
        finish("Could not update SketchUp MCP because #{e.message}. Try again later.")
      end
    end

    def finish(message = nil)
      @busy = false
      UI.messagebox(message) if @manual && message
      @manual = false
    end
  end

  unless file_loaded?(__FILE__)
    UI.menu('Extensions').add_item('Check for SketchUp MCP updates') { check(manual: true) }
    UI.start_timer(10, false) { check }
    file_loaded(__FILE__)
  end
end
