module Spektr
  class Checks
    class Deserialize < Base

      def initialize(app, target)
        super
        @name = "Unsafe object deserialization"
        @type = "Insecure Deserialization"
        @targets = ["Spektr::Targets::Base", "Spektr::Targets::Controller", "Spektr::Targets::Routes", "Spektr::Targets::View"]
      end

      def run
        return unless super
        check_csv
        check_yaml
        check_marshal
        check_oj
      end

      def check_csv
        check_method(:load, :CSV)
      end

      def check_yaml
        %i[YAML Psych].each do |receiver|
          %i[load_documents load_stream parse_documents parse_stream unsafe_load].each do |method|
            check_method(method, receiver)
          end
          # Psych 4 (Ruby 3.1+) made `load` safe by default, earlier versions
          # instantiate arbitrary objects.
          check_method(:load, receiver, safe_yaml_load? ? :medium : :high)
        end
      end

      def safe_yaml_load?
        psych = @app.gem_specs&.find { |spec| spec.name == "psych" }
        return psych.version >= Gem::Version.new("4.0") if psych

        version = @app.ruby_version.to_s[/\d+\.\d+(\.\d+)?/]
        version && Gem::Version.new(version) >= Gem::Version.new("3.1")
      end

      def check_marshal
        [:load, :restore].each do |method|
          check_method(method, :Marshal)
        end
      end

      def check_oj
        check_method(:object_load, :Oj)
        safe_default = false
        safe_default = true if @target.find_calls(:mimic_JSON, :Oj).any?
        call = @target.find_calls(:default_options=, :Oj).last
        safe_default = true if call && call.arguments.arguments.first.elements.find{|e| e.key.unescaped == "mode" }.value.unescaped != "object"
        unless safe_default
          check_method(:load, :Oj)
        end
      end

      def check_method(method, receiver, confidence = :high)
        calls = @target.find_calls(method, receiver)
        calls.each do |call|
          if user_input?(call.arguments&.arguments&.first)
            warn! @target, self, call.location, "#{receiver}.#{method} is called with user supplied value", confidence
          end
        end
      end
    end
  end
end
