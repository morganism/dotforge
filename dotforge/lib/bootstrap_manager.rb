# frozen_string_literal: true
# lib/bootstrap_manager.rb — Fresh machine bootstrap engine
require_relative 'db'
require 'fileutils'
require 'open3'

module DotForge
  class BootstrapManager
    attr_reader :steps, :results

    def initialize(config:)
      @config  = config
      @db      = DB.instance
      @steps   = build_steps
      @results = []
    end

    # Run all steps. Yields step_result hash after each step.
    def run!(dry_run: false, &block)
      @results = []
      @steps.each_with_index do |step, i|
        @db.log(:info, 'bootstrap', "Step #{i + 1}/#{@steps.size}: #{step[:name]}")
        result = execute_step(step, dry_run: dry_run)
        @results << result
        yield(result) if block_given?
        break if result[:status] == :failed && !step[:continue_on_error]
      end
      @results
    end

    def status
      {
        total:   @steps.size,
        done:    @results.size,
        passed:  @results.count { |r| r[:status] == :passed },
        skipped: @results.count { |r| r[:status] == :skipped },
        failed:  @results.count { |r| r[:status] == :failed }
      }
    end

    private

    def build_steps
      raw = @config.dig('bootstrap', 'steps') || []
      raw.map.with_index do |s, i|
        {
          name:              s['name'] || "step_#{i}",
          type:              s['type'] || 'command',
          os:                Array(s['os'] || ['*']),
          command:           s['command'],
          check:             s['check'],
          source:            s['source'],
          mappings:          s['mappings'] || {},
          backup:            !!s['backup'],
          continue_on_error: !!s['continue_on_error']
        }
      end
    end

    def execute_step(step, dry_run:)
      result = { name: step[:name], status: :pending, output: '', error: '' }

      # OS filter
      unless os_match?(step[:os])
        result[:status] = :skipped
        result[:output] = "Skipped: OS mismatch (#{step[:os].join(', ')} required)"
        @db.log(:info, 'bootstrap', "#{step[:name]}: skipped (OS)")
        return result
      end

      # Pre-check
      if step[:check] && check_passes?(step[:check])
        result[:status] = :skipped
        result[:output] = "Already satisfied: #{step[:check]}"
        @db.log(:info, 'bootstrap', "#{step[:name]}: skipped (already done)")
        return result
      end

      if dry_run
        result[:status] = :dry_run
        result[:output] = "Would execute: #{step[:command] || step[:type]}"
        return result
      end

      case step[:type]
      when 'command' then run_command_step(step, result)
      when 'symlink' then run_symlink_step(step, result)
      when 'copy'    then run_copy_step(step, result)
      when 'git'     then run_git_step(step, result)
      else
        result[:status] = :failed
        result[:error]  = "Unknown step type: #{step[:type]}"
      end

      @db.log(result[:status] == :passed ? :info : :error,
              'bootstrap', "#{step[:name]}: #{result[:status]}")
      result
    end

    def run_command_step(step, result)
      stdout, stderr, status = Open3.capture3(
        { 'HOME' => ENV['HOME'], 'PATH' => ENV['PATH'] },
        step[:command], { timeout: 300 }
      )
      result[:output] = stdout.strip
      result[:error]  = stderr.strip
      result[:status] = status.success? ? :passed : :failed
    rescue Errno::ENOENT => e
      result[:status] = :failed
      result[:error]  = e.message
    end

    def run_symlink_step(step, result)
      source   = File.expand_path(step[:source])
      mappings = step[:mappings]
      errors   = []
      output   = []

      mappings.each do |src_name, dst_path|
        src = File.join(source, src_name)
        dst = File.expand_path(dst_path)

        unless File.exist?(src)
          errors << "Source not found: #{src}"
          next
        end

        if File.exist?(dst) || File.symlink?(dst)
          if step[:backup]
            backup = "#{dst}.dotforge_backup.#{Time.now.strftime('%Y%m%d_%H%M%S')}"
            FileUtils.mv(dst, backup)
            output << "Backed up #{dst} -> #{backup}"
          else
            FileUtils.rm_rf(dst)
          end
        end

        FileUtils.mkdir_p(File.dirname(dst))
        File.symlink(src, dst)
        output << "Linked #{dst} -> #{src}"
      end

      result[:output] = output.join("\n")
      result[:error]  = errors.join("\n")
      result[:status] = errors.empty? ? :passed : :failed
    rescue => e
      result[:status] = :failed
      result[:error]  = e.message
    end

    def run_copy_step(step, result)
      src = File.expand_path(step[:source])
      dst = File.expand_path(step[:dest] || '.')
      FileUtils.mkdir_p(dst)
      FileUtils.cp_r(src, dst)
      result[:status] = :passed
      result[:output] = "Copied #{src} -> #{dst}"
    rescue => e
      result[:status] = :failed
      result[:error]  = e.message
    end

    def run_git_step(step, result)
      cmd = step[:command] || "git clone #{step[:source]} #{step[:dest]}"
      stdout, stderr, status = Open3.capture3(cmd)
      result[:output] = stdout.strip
      result[:error]  = stderr.strip
      result[:status] = status.success? ? :passed : :failed
    rescue => e
      result[:status] = :failed
      result[:error]  = e.message
    end

    def check_passes?(cmd)
      system("#{cmd} > /dev/null 2>&1")
    rescue
      false
    end

    def os_match?(os_list)
      return true if os_list.include?('*') || os_list.empty?
      current = case RUBY_PLATFORM
                when /darwin/ then 'macos'
                when /linux/  then 'linux'
                else 'unknown'
                end
      os_list.map(&:downcase).include?(current)
    end
  end
end
