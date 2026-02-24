# frozen_string_literal: true
# lib/plugins/webhook_plugin.rb
require_relative 'base_plugin'
require 'net/http'
require 'json'
require 'openssl'

module DotForge
  module Plugins
    class WebhookPlugin < Base
      def on_remote_changed(files)
        fire_event('remote_changed', { files: files, machine: hostname })
      end

      def on_local_changed(files)
        fire_event('local_changed', { files: files, machine: hostname })
      end

      def on_sync_complete(result)
        fire_event('sync_complete', result)
      end

      def on_tag(tag_name)
        fire_event('tag_created', { tag: tag_name, machine: hostname })
      end

      private

      def fire_event(event, payload)
        hooks = @db.webhooks(event: event)
        hooks.each do |hook|
          deliver(hook, event, payload)
        end
      end

      def deliver(hook, event, payload)
        body = JSON.generate({
          event:      event,
          timestamp:  Time.now.iso8601,
          dotforge:   { version: DotForge::VERSION },
          payload:    payload
        })

        uri  = URI.parse(hook['url'])
        http = Net::HTTP.new(uri.host, uri.port)
        http.use_ssl     = uri.scheme == 'https'
        http.read_timeout = 10
        http.open_timeout = 5

        req = Net::HTTP::Post.new(uri.request_uri)
        req['Content-Type'] = 'application/json'
        req['User-Agent']   = "DotForge/#{DotForge::VERSION}"
        req['X-DotForge-Event'] = event

        if hook['secret'] && !hook['secret'].empty?
          sig = OpenSSL::HMAC.hexdigest('SHA256', hook['secret'], body)
          req['X-DotForge-Signature'] = "sha256=#{sig}"
        end

        req.body = body
        resp = http.request(req)

        @db.webhook_log(
          webhook_id: hook['id'], event: event,
          status: resp.code.to_i, response: resp.body[0..500]
        )
        log(:info, "Webhook #{hook['name']} => #{resp.code}")
      rescue => e
        log(:error, "Webhook #{hook['name']} failed: #{e.message}")
        @db.webhook_log(
          webhook_id: hook['id'], event: event,
          status: 0, response: e.message
        )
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
