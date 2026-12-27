# frozen_string_literal: true

require 'fileutils'
require 'minitest/autorun'
require 'minitest/mock'
require 'tmpdir'

ENV['LOCALAPPDATA'] = Dir.mktmpdir
MB_YESNO = 4
IDYES = 6

module UI
  class << self
    attr_accessor :answer, :messages

    def menu(_) = self
    def add_item(_) = nil
    def start_timer(*) = nil

    def messagebox(text, _type = 0)
      messages << text
      answer
    end
  end
end

module Sketchup
  class << self
    attr_accessor :defaults, :closed

    def write_default(_, key, value) = defaults[key] = value
    def read_default(_, key, fallback) = defaults.fetch(key, fallback)
    def quit = self.closed = true
  end

  module Http
    GET = 'GET'
    Response = Struct.new(:status_code, :body, :headers)

    class Request
      class << self
        attr_accessor :pages, :urls
      end

      def initialize(url, _method) = @url = url

      def start
        self.class.urls << @url
        yield self, self.class.pages[@url]
      end
    end
  end
end

def file_loaded?(_) = false
def file_loaded(_) = nil

require_relative 'updater'

class UpdaterTest < Minitest::Test
  Http = Sketchup::Http
  Updater = SketchupMCPUpdater
  SETUP_URL = Updater::RELEASE + Updater::SETUP
  SIGNER = OpenSSL::PKey.generate_key('ED25519')
  Updater.send(:remove_const, :KEY)
  Updater::KEY = [SIGNER.public_to_der].pack('m0')

  def setup
    FileUtils.mkdir_p(File.dirname(Updater::VERSION_FILE))
    File.write(Updater::VERSION_FILE, "0.9.0\n")
    UI.messages = []
    UI.answer = IDYES
    Sketchup.defaults = {}
    Sketchup.closed = false
    Http::Request.urls = []
    Http::Request.pages = {
      SETUP_URL => Http::Response.new(302, '', { 'Location' => 'https://files.example/setup' }),
      'https://files.example/setup' => Http::Response.new(200, 'installer', {})
    }
    release('0.10.0')
  end

  def release(version, signer: SIGNER)
    signed = JSON.generate(version: version, sha256: Digest::SHA256.hexdigest('installer'))
    listing = JSON.generate(signed: signed, signature: [signer.sign(nil, signed)].pack('m0'))
    Http::Request.pages["#{Updater::RELEASE}latest.json"] = Http::Response.new(200, listing, {})
  end

  def check(manual: false)
    launched = []
    Process.stub(:spawn, ->(*args) { launched << args; 1 }) do
      Process.stub(:detach, nil) { Updater.check(manual: manual) }
    end
    launched
  end

  def test_yes_runs_the_verified_installer_and_closes_sketchup
    launched = check
    assert_equal %w[/SILENT /UPDATE=1], launched[0].drop(1)
    assert_equal 'installer', File.binread(launched[0][0])
    assert Sketchup.closed
  end

  def test_no_leaves_sketchup_open_and_waits_a_day
    UI.answer = 7
    assert_empty check
    refute Sketchup.closed
    check
    assert_equal 1, UI.messages.size
    check(manual: true)
    assert_equal 2, UI.messages.size
  end

  def test_failed_start_after_yes_is_reported
    Process.stub(:spawn, ->(*) { raise 'Windows blocked it' }) { Updater.check }
    refute Sketchup.closed
    assert_match(/Windows blocked it/, UI.messages[1])
  end

  def test_damaged_download_never_runs
    Http::Request.pages['https://files.example/setup'].body = 'tampered'
    assert_empty check(manual: true)
    assert_match(/download is damaged/, UI.messages[0])
  end

  def test_release_signed_with_another_key_never_downloads
    release('0.10.0', signer: OpenSSL::PKey.generate_key('ED25519'))
    assert_empty check(manual: true)
    assert_match(/not signed/, UI.messages[0])
    refute_includes Http::Request.urls, SETUP_URL
  end

  def test_older_current_and_offline_stay_quiet_at_startup
    %w[0.8.0 0.9.0].each do |version|
      release(version)
      assert_empty check
    end
    Http::Request.pages = {}
    assert_empty check
    assert_empty UI.messages
    check(manual: true)
    assert_match(/GitHub did not answer/, UI.messages[0])
  end

  def test_plain_http_redirect_is_refused
    Http::Request.pages[SETUP_URL] = Http::Response.new(302, '', { 'location' => 'http://files.example/setup' })
    assert_empty check
    refute_includes Http::Request.urls, 'http://files.example/setup'
  end
end
