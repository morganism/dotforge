# frozen_string_literal: true
# lib/plugins/slack_plugin.rb
require_relative 'base_plugin'
require 'net/http'
require 'json'

module DotForge
  module Plugins
    class SlackPlugin < Base
      def on_remote_changed(files)
        post_message(
          text: ":arrows_counterclockwise: *Remote changes detected* on `#{hostname}`",
          attachments: [{
            color: '#F7B731',
            fields: [{
              title: 'Changed Files',
              value: files.first(10).map { |f| "`#{f}`" }.join(', '),
              short: false
            }]
          }]
        )
      end

      def on_local_changed(files)
        post_message(
          text: ":pencil: *Local changes detected* on `#{hostname}`",
          attachments: [{
            color: '#45AAF2',
            fields: [{
              title: 'Modified Files',
              value: files.first(10).map { |f| "`#{f}`" }.join(', '),
              short: false
            }]
          }]
        )
      end

      def on_sync_complete(result)
        status = result[:success] ? ':white_check_mark: *Sync complete*' : ':x: *Sync failed*'
        post_message(text: "#{status} on `#{hostname}`")
      end

      def on_tag(tag_name)
        post_message(text: ":label: Tagged `#{tag_name}` on `#{hostname}`")
      end

      def on_error(error)
        post_message(text: ":rotating_light: *DotForge error* on `#{hostname}`: #{error.message}")
      end

      private

      def post_message(payload)
        webhook_url = @config['webhook_url'] ||
          @db.kv_get('plugins.slack.webhook_url')
        return unless webhook_url

        body = JSON.generate({ username: 'DotForge', icon_emoji: ':gear:' }.merge(payload))

        uri  = URI.parse(webhook_url)
        http = Net::HTTP.new(uri.host, uri.port)
        http.use_ssl      = true
        http.read_timeout = 10

        req              = Net::HTTP::Post.new(uri.request_uri)
        req['Content-Type'] = 'application/json'
        req.body         = body

        resp = http.request(req)
        log(:info, "Slack response: #{resp.code}")
      rescue => e
        log(:error, "Slack post failed: #{e.message}")
      end

      def hostname
        require 'socket'
        Socket.gethostname
      rescue
        'unknown'
      end
    end
  end
end
