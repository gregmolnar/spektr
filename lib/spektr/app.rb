module Spektr
  class App
    CONFIDENCE_LEVELS = { low: 0, medium: 1, high: 2 }.freeze

    attr_accessor :root, :checks, :initializers, :controllers, :models, :views, :lib_files, :app_files, :config_files, :routes, :warnings, :errors,
                  :production_config, :json_escapes_html, :open_redirects_raise, :min_confidence
    attr_writer :rails_version, :gem_specs, :ruby_version

    def initialize(checks:, ignore: [], root: './', min_confidence: :low)
      @root = root
      @checks = checks
      @controllers = []
      @models = []
      @views = []
      @initializers = []
      @routes = []
      @lib_files = []
      @app_files = []
      @config_files = []
      @warnings = []
      @errors = []
      @json_output = {
        app: {},
        advisories: []
      }
      @ignore = ignore
      @min_confidence = normalize_confidence(min_confidence)
    end

    def load
      loaded_files = []

      config_path = File.join(@root, 'config', 'environments', 'production.rb')
      @production_config = load_target(Targets::Config, config_path) if File.exist?(config_path)

      @initializers = load_targets(Targets::Base, initializer_paths, loaded_files)
      @controllers = load_targets(Targets::Controller, controller_paths, loaded_files)
      @models = load_targets(Targets::Model, model_paths, loaded_files)
      @views = load_targets(Targets::View, view_paths, loaded_files)
      routes_path = File.join(@root, 'config', 'routes.rb')
      @routes = File.exist?(routes_path) ? load_targets(Targets::Routes, [routes_path], loaded_files) : []
      loaded_files << config_path
      # TODO: load non-app lib too
      @lib_files = load_remaining(find_files('lib'), loaded_files)
      # Everything else under app/ (helpers, jobs, mailers, channels, services, components, ...)
      @app_files = load_remaining(find_files('app'), loaded_files)
      # Top-level config files such as application.rb. Development and test
      # environment configs are skipped on purpose: they legitimately enable
      # settings (e.g. detailed exceptions) that would be findings in production.
      @config_files = load_remaining(config_file_paths, loaded_files)
      self
    end

    def scan!
      @checks.each do |check|
        targets.each do |target|
          check.new(self, target).run
        rescue StandardError => e
          record_error(target.path, e, check)
        end
      end
      self
    end

    def taint
      @taint ||= Taint.new(self)
    end

    def model_taint
      @model_taint ||= ModelTaint.new(self)
    end

    def model_index
      @model_index ||= ModelIndex.new(self)
    end

    def render_graph
      @render_graph ||= RenderGraph.new(self)
    end

    def targets
      [
        *@controllers, *@views, *@models, *@routes, *@initializers,
        *@lib_files, *@app_files, *@config_files, @production_config
      ].compact
    end

    def report
      @json_output = {
        app: {
          rails_version: rails_version&.to_s,
          ruby_version: ruby_version,
          initializers: @initializers.size,
          controllers: @controllers.size,
          models: @models.size,
          views: @views.size,
          routes: @routes.size,
          lib_files: @lib_files.size,
          app_files: @app_files.size,
          config_files: @config_files.size
        },
        advisories: []
      }

      min_level = CONFIDENCE_LEVELS.fetch(normalize_confidence(@min_confidence), 0)

      @warnings.each do |warning|
        next if @ignore.include?(warning.fingerprint)
        next if CONFIDENCE_LEVELS.fetch(normalize_confidence(warning.confidence), 0) < min_level

        @json_output[:advisories] << {
          name: warning.check.name,
          type: warning.check.type,
          confidence: normalize_confidence(warning.confidence).to_s,
          description: warning.message,
          path: warning.path,
          location: warning.location&.start_line,
          line: warning.line,
          check: warning.check.class.name,
          fingerprint: warning.fingerprint
        }
      end

      @json_output[:errors] = @errors
      @json_output[:summary] = []
      @json_output[:checks] = @checks.collect(&:name)

      @json_output[:advisories].group_by { |a| a[:name] }.each do |n, i|
        @json_output[:summary] << {
          n => i.size
        }
      end
      @json_output
    end

    def initializer_paths
      @initializer_paths ||= find_files('config/initializers')
    end

    def controller_paths
      @controller_paths ||= find_files('app/**/controllers')
    end

    def model_paths
      @model_paths ||= find_files('app/**/models')
    end

    # HTML, Turbo Stream and JavaScript templates, with variants
    # (show.html+phone.erb).
    VIEW_FILE = /\.(?:(?:html|turbo_stream)(?:\+[\w-]+)?\.(?:erb|haml|slim)|js\.erb|rhtml)\z/

    def view_paths
      @view_paths ||= Dir.glob(File.join(@root, 'app', '**', '*.{erb,haml,slim,rhtml}')).grep(VIEW_FILE)
                         .reject { |path| path.include?('/app/assets/') }
    end

    def config_file_paths
      Dir.glob(File.join(@root, 'config', '*.rb'))
    end

    def load_remaining(paths, loaded_files)
      load_targets(Targets::Base, paths.reject { |path| loaded_files.include?(path) }, loaded_files)
    end

    def load_targets(klass, paths, loaded_files)
      paths.filter_map do |path|
        loaded_files << path
        load_target(klass, path)
      end
    end

    # A file that cannot be read or compiled is reported and skipped instead of
    # aborting the whole scan.
    def load_target(klass, path)
      klass.new(path, File.read(path, encoding: 'utf-8'))
    rescue StandardError => e
      record_error(path, e)
      nil
    end

    def record_error(path, error, check = nil)
      ::Spektr.logger.warn "#{check&.name || 'Loading'} failed on #{path}: #{error.class}: #{error.message}"
      ::Spektr.logger.debug error.backtrace&.join("\n")
      @errors << {
        path: path.to_s.delete_prefix(@root.to_s),
        check: check&.name,
        error: "#{error.class}: #{error.message}"
      }
    end

    def find_files(path, extensions = 'rb')
      Dir.glob(File.join(@root, path, '**', "*.#{extensions}"))
    end

    def lockfile_parser
      return @lockfile_parser if defined?(@lockfile_parser)

      lockfile = File.join(@root, 'Gemfile.lock')
      @lockfile_parser = File.exist?(lockfile) ? Bundler::LockfileParser.new(Bundler.read_file(lockfile)) : nil
    end

    def gem_specs
      return @gem_specs if defined?(@gem_specs)

      @gem_specs = lockfile_parser&.specs
    end

    def has_gem?(name)
      return false unless gem_specs

      gem_specs.any? { |spec| spec.name == name }
    end

    # The Rails version from Gemfile.lock: the rails gem, or its components for
    # apps that do not depend on rails itself. nil when unknown.
    def rails_version
      return @rails_version if defined?(@rails_version) && @rails_version
      return unless gem_specs

      spec = %w[rails railties actionpack activerecord].lazy.filter_map do |name|
        gem_specs.find { |each| each.name == name }
      end.first
      @rails_version = spec && Gem::Version.new(spec.version)
    end

    # The Ruby version from .ruby-version, Gemfile.lock, or .tool-versions.
    # nil when unknown.
    def ruby_version
      return @ruby_version if defined?(@ruby_version)

      @ruby_version = detect_ruby_version
    end

    def ruby_version_source
      ruby_version
      @ruby_version_source || '.ruby-version'
    end

    private

    def normalize_confidence(value)
      sym = value.to_s.downcase.to_sym
      CONFIDENCE_LEVELS.key?(sym) ? sym : :low
    end

    def detect_ruby_version
      version_file = File.join(@root, '.ruby-version')
      if File.exist?(version_file)
        version = File.read(version_file).lines.first&.strip&.slice(/\d+\.\d+(?:\.\d+)?/)
        if version
          @ruby_version_source = '.ruby-version'
          return version
        end
      end

      if (lockfile_ruby = lockfile_parser&.ruby_version)
        version = lockfile_ruby[/\d+\.\d+(?:\.\d+)?/]
        if version
          @ruby_version_source = 'Gemfile.lock'
          return version
        end
      end

      tool_versions = File.join(@root, '.tool-versions')
      if File.exist?(tool_versions)
        line = File.readlines(tool_versions).find { |l| l.match?(/^\s*ruby\s+/) }
        version = line&.sub(/^\s*ruby\s+/, '')&.slice(/\d+\.\d+(?:\.\d+)?/)
        if version
          @ruby_version_source = '.tool-versions'
          return version
        end
      end

      nil
    end
  end
end
