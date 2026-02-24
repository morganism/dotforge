# frozen_string_literal: true
# lib/notifier.rb — Cross-platform notifications with button support
require_relative 'db'

module DotForge
  class Notifier
    BUTTONS = %w[Update Later Details Cancel].freeze

    # Show a notification and return the action chosen by the user.
    # Runs asynchronously — writes action back to DB when resolved.
    #
    # type:       :remote_changed | :local_changed | :bootstrap | :error
    # title:      Short heading
    # body:       Detail text
    # file_path:  Optional file that triggered this
    # options:    Hash of extra options (suppress_update: true hides Update button)
    def self.notify(type:, title:, body:, file_path: nil, options: {})
      notif_id = DB.instance.notification_create(
        type: type.to_s, title: title, body: body,
        file_path: file_path, meta: options
      )
      DB.instance.log(:info, 'notifier', "Dispatching notification ##{notif_id}: #{title}")

      Thread.new do
        action = dispatch(type: type, title: title, body: body,
                          file_path: file_path, options: options)
        DB.instance.notification_update(notif_id, status: 'resolved', action: action)
        DB.instance.log(:info, 'notifier', "Notification ##{notif_id} resolved: #{action}")
        yield(action, notif_id) if block_given?
      rescue => e
        DB.instance.log(:error, 'notifier', "Notification error: #{e.message}")
      end

      notif_id
    end

    def self.os
      @os ||= case RUBY_PLATFORM
              when /darwin/i  then :macos
              when /linux/i   then :linux
              else :unknown
              end
    end

    private

    def self.dispatch(type:, title:, body:, file_path:, options:)
      buttons = build_buttons(type, options)
      case os
      when :macos then macos_notify(title, body, buttons)
      when :linux then linux_notify(title, body, buttons)
      else
        $stderr.puts "[DotForge] Notification: #{title} — #{body}"
        'unknown'
      end
    end

    # ── macOS — AppleScript display dialog ─────────────────────────────────
    def self.macos_notify(title, body, buttons)
      # Build button list string for AppleScript: {"Update", "Later", "Cancel"}
      btn_str   = buttons.map { |b| %("#{b}") }.join(', ')
      default_b = buttons.first
      cancel_b  = buttons.include?('Cancel') ? 'Cancel' : buttons.last

      script = <<~APPLESCRIPT
        tell application "System Events"
          set answer to button returned of (display dialog #{appl_str(body)} ¬
            with title #{appl_str("DotForge — #{title}")} ¬
            buttons {#{btn_str}} ¬
            default button #{appl_str(default_b)} ¬
            cancel button #{appl_str(cancel_b)} ¬
            with icon caution)
          return answer
        end tell
      APPLESCRIPT

      result = `osascript -e '#{script.gsub("'", "'\\''")}' 2>/dev/null`.chomp

      # osascript exits non-zero when Cancel is clicked
      if $?.exitstatus != 0 && result.empty?
        'Cancel'
      else
        result.empty? ? 'Cancel' : result
      end
    rescue => e
      $stderr.puts "[DotForge] macOS notify error: #{e.message}"
      'error'
    end

    # Helper: wrap a string in AppleScript-safe double-quoted form
    def self.appl_str(str)
      '"' + str.to_s.gsub('\\', '\\\\\\\\').gsub('"', '\\"') + '"'
    end

    # ── Linux — zenity or notify-send fallback ──────────────────────────────
    def self.linux_notify(title, body, buttons)
      if system('which zenity > /dev/null 2>&1')
        linux_zenity(title, body, buttons)
      else
        linux_notify_send(title, body)
      end
    end

    def self.linux_zenity(title, body, buttons)
      extra_btns = buttons.reject { |b| ['OK', 'Cancel'].include?(b) }
                          .map { |b| "--extra-button=#{b}" }.join(' ')
      ok_label     = buttons.first
      cancel_label = buttons.include?('Cancel') ? 'Cancel' : buttons.last

      output = `zenity --question \
        --title="DotForge — #{title}" \
        --text="#{body.gsub('"', '\\"')}" \
        --ok-label="#{ok_label}" \
        --cancel-label="#{cancel_label}" \
        #{extra_btns} 2>/dev/null`.chomp

      case $?.exitstatus
      when 0   then ok_label
      when 1   then cancel_label
      else output.empty? ? cancel_label : output
      end
    rescue => e
      $stderr.puts "[DotForge] zenity error: #{e.message}"
      'error'
    end

    def self.linux_notify_send(title, body)
      system("notify-send -a DotForge -u normal '#{title}' '#{body}' 2>/dev/null")
      'notify-sent'
    end

    # ── Button set builder ─────────────────────────────────────────────────
    def self.build_buttons(type, options)
      btns = []
      case type.to_sym
      when :remote_changed
        btns << 'Update' unless options[:suppress_update]
        btns << 'Later' << 'Details' << 'Cancel'
      when :local_changed
        btns << 'Commit' << 'Later' << 'Details' << 'Cancel'
      when :bootstrap
        btns << 'Run Bootstrap' << 'Later' << 'Cancel'
      when :error
        btns << 'Details' << 'Cancel'
      else
        btns << 'OK' << 'Later' << 'Cancel'
      end
      btns
    end
  end
end
