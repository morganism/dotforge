# frozen_string_literal: true
# lib/tagger.rb — Git timestamp tagging
require_relative 'db'

module DotForge
  class Tagger
    def initialize(repo_path:)
      @repo_path = File.expand_path(repo_path)
      @db        = DB.instance
    end

    # Create a timestamp tag with optional comment
    # Returns { tag_name:, sha:, success: }
    def tag!(comment: nil, prefix: 'dotforge')
      sha      = current_sha
      ts       = Time.now.strftime('%Y%m%d_%H%M%S')
      host     = hostname_slug
      tag_name = [prefix, host, ts].compact.join('-')

      message  = [
        "DotForge snapshot",
        "Host:    #{Socket.gethostname rescue 'unknown'}",
        "Time:    #{Time.now.strftime('%Y-%m-%d %H:%M:%S %Z')}",
        "Commit:  #{sha}",
        comment ? "Comment: #{comment}" : nil
      ].compact.join("\n")

      git("tag -a #{tag_name} -m #{message.inspect}")

      @db.tag_record(name: tag_name, commit: sha, comment: comment)
      @db.log(:info, 'tagger', "Tagged: #{tag_name} @ #{sha[0..7]}")

      { tag_name: tag_name, sha: sha, success: true }
    rescue => e
      @db.log(:error, 'tagger', "Tag failed: #{e.message}")
      { tag_name: nil, sha: nil, success: false, error: e.message }
    end

    # Push tags to remote
    def push_tags!
      git('push origin --tags')
      @db.log(:info, 'tagger', 'Tags pushed to remote')
      true
    rescue => e
      @db.log(:error, 'tagger', "Push tags failed: #{e.message}")
      false
    end

    def list_tags(limit: 20)
      out = git("tag --sort=-creatordate --format='%(refname:short)|%(creatordate:short)|%(subject)' | head -#{limit}")
      out.strip.split("\n").map do |line|
        name, date, subject = line.split('|', 3)
        { name: name, date: date, subject: subject }
      end
    rescue
      []
    end

    private

    def current_sha
      git('rev-parse HEAD').strip
    end

    def hostname_slug
      require 'socket'
      Socket.gethostname.downcase.gsub(/[^a-z0-9]/, '-')[0..20]
    rescue
      'host'
    end

    def git(cmd)
      out = `git -C #{@repo_path} #{cmd} 2>&1`
      raise "git failed: #{out}" unless $?.success?
      out
    end
  end
end
