# frozen_string_literal: true
# lib/routes/tag_routes.rb
module DotForge
  module Routes
    module TagRoutes
      FEATURE     = 'tags'
      PRIORITY    = 20
      SOURCE_FILE = __FILE__

      def self.registered(app)
        app.get '/api/tags' do
          json db.tags(limit: params[:limit]&.to_i || 50)
        end

        app.post '/api/tags' do
          body    = JSON.parse(request.body.read) rescue {}
          comment = body['comment']
          prefix  = body['prefix'] || 'dotforge'
          tagger  = Tagger.new(repo_path: engine.config.repo_path)
          result  = tagger.tag!(comment: comment, prefix: prefix)
          engine.plugins.emit(:tag, result[:tag_name]) if result[:success]
          json result
        end

        app.post '/api/tags/push' do
          tagger = Tagger.new(repo_path: engine.config.repo_path)
          json({ success: tagger.push_tags! })
        end

        app.delete '/api/tags/:name' do
          out = `git -C #{engine.config.repo_path} tag -d #{params[:name].shellescape} 2>&1`
          json({ success: $?.success?, output: out.strip })
        end
      end
    end
  end
end
