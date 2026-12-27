# frozen_string_literal: true

require_relative 'bridge'
require_relative 'session'
require_relative 'query'
require_relative 'geometry'
require_relative 'views'

module SketchupMCP
  class RevisionObserver < Sketchup::ModelObserver
    def initialize(session, bridge)
      @session = session
      @bridge = bridge
    end

    def onPostSaveModel(model)
      return unless model == @session.model && model == Sketchup.active_model

      @bridge.publish(@session.id, Sketchup.version, @session.title)
    rescue SystemCallError => e
      warn "SketchUp MCP could not refresh the discovery title: #{e.message}"
    end

    def onTransactionCommit(_model)
      @session.changed!
    end

    alias onTransactionUndo onTransactionCommit
    alias onTransactionRedo onTransactionCommit
    alias onActivePathChanged onTransactionCommit
  end

  class Host < Sketchup::AppObserver
    def start
      return if @bridge

      @bridge = Bridge.new
      @bridge.start
      attach(Sketchup.active_model)
      @timer = UI.start_timer(0.025, true) { tick }
    rescue StandardError => e
      stop
      UI.messagebox("SketchUp MCP could not start: #{e.message}")
    end

    def stop
      UI.stop_timer(@timer) if @timer
      @timer = nil
      detach
      @bridge&.close
      @bridge = nil
    end

    def onQuit
      stop
    end

    def expectsStartupModelNotifications
      true
    end

    def onOpenModel(model)
      attach(model) if @bridge
    end

    alias onNewModel onOpenModel

    def menu
      items = UI.menu('Extensions').add_submenu('SketchUp MCP')
      items.add_item('Start local bridge') { start }
      items.add_item('Stop local bridge') { stop }
      toggle = items.add_item('Allow advanced Ruby for this model session') do
        @session.allow_ruby = !@session.allow_ruby if @session
      end
      items.set_validation_proc(toggle) do
        @session ? (@session.allow_ruby ? MF_CHECKED : MF_UNCHECKED) : MF_GRAYED
      end
    end

    private

    def attach(model)
      detach
      return unless model

      @session = Session.new(model)
      @observer = RevisionObserver.new(@session, @bridge)
      model.add_observer(@observer)
      @bridge.publish(@session.id, Sketchup.version, @session.title)
    end

    def detach
      @bridge&.unpublish
      @session&.retire!
      @session.model.remove_observer(@observer) if @session&.model&.valid?
      @session = @observer = nil
    end

    def tick
      return if @busy || !@bridge

      @busy = true
      begin
        active = Sketchup.active_model
        attach(active) unless @session&.model == active
        @bridge.tick(@session) if @session
      ensure
        @busy = false
      end
    end
  end

  unless file_loaded?(__FILE__)
    @host = Host.new
    Sketchup.add_observer(@host)
    @host.menu
    @host.start
    file_loaded(__FILE__)
  end
end
