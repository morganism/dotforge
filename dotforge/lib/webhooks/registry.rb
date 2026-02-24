# frozen_string_literal: true
# lib/webhooks/registry.rb — Canonical event registry
module DotForge
  module Webhooks
    module Registry
      # All events DotForge can fire (outbound) or receive (inbound)
      EVENTS = {
        # ── Outbound events (fired by DotForge) ──────────────────────────
        'remote_changed'  => { direction: :outbound, description: 'Remote repo has commits not in local' },
        'local_changed'   => { direction: :outbound, description: 'Local files have uncommitted changes' },
        'sync_complete'   => { direction: :outbound, description: 'A pull or push completed' },
        'sync_failed'     => { direction: :outbound, description: 'A sync operation failed' },
        'tag_created'     => { direction: :outbound, description: 'A timestamped tag was created' },
        'bootstrap_start' => { direction: :outbound, description: 'Bootstrap run started' },
        'bootstrap_step'  => { direction: :outbound, description: 'Bootstrap step completed' },
        'bootstrap_done'  => { direction: :outbound, description: 'Bootstrap run finished' },
        'config_changed'  => { direction: :outbound, description: 'Config was saved and reloaded' },
        'feature_toggled' => { direction: :outbound, description: 'A feature flag was toggled' },
        'error'           => { direction: :outbound, description: 'An error occurred' },
        'ping'            => { direction: :outbound, description: 'Connectivity test' },

        # ── Inbound events (received from third parties) ──────────────────
        'github.push'            => { direction: :inbound, provider: 'github',  description: 'GitHub push event' },
        'github.pull_request'    => { direction: :inbound, provider: 'github',  description: 'GitHub PR event' },
        'github.workflow_run'    => { direction: :inbound, provider: 'github',  description: 'GitHub Actions run' },
        'github.release'         => { direction: :inbound, provider: 'github',  description: 'GitHub release published' },
        'stripe.payment_intent'  => { direction: :inbound, provider: 'stripe',  description: 'Stripe payment event' },
        'stripe.customer'        => { direction: :inbound, provider: 'stripe',  description: 'Stripe customer event' },
        'slack.event'            => { direction: :inbound, provider: 'slack',   description: 'Slack event API' },
        'custom'                 => { direction: :inbound, provider: 'custom',  description: 'Generic inbound webhook' },
      }.freeze

      def self.all_events
        EVENTS.map { |name, meta| { name: name }.merge(meta) }
      end

      def self.outbound_events
        all_events.select { |e| e[:direction] == :outbound }.map { |e| e[:name] }
      end

      def self.inbound_events
        all_events.select { |e| e[:direction] == :inbound }.map { |e| e[:name] }
      end

      def self.known?(name)
        EVENTS.key?(name.to_s)
      end

      def self.describe(name)
        EVENTS[name.to_s]
      end
    end
  end
end
