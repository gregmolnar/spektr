module Spektr
  class Checks
    # Detects skip_before_action / skip_before_filter on authentication or CSRF
    # filters without an :only allowlist.
    class SkipBeforeAction < Base
      SKIP_METHODS = %i[skip_before_action skip_before_filter skip_action_callback skip_filter].freeze
      CSRF_FILTER = /\Averify_authenticity_token\z/
      AUTH_FILTER = /\A(?:authenticate\w*|require_(?:login|auth\w*|user\w*|admin\w*)|login_required|authorize\w*|ensure_(?:logged_in|authenticated|auth\w*)|check_auth\w*)!?\z/i

      def initialize(app, target)
        super
        @name = "Skip Before Action"
        @type = "Authentication"
        @targets = ["Spektr::Targets::Controller"]
      end

      def run
        return unless super

        SKIP_METHODS.each do |method|
          @target.find_calls(method).each do |call|
            check_skip(call)
          end
        end
      end

      private

      def check_skip(call)
        args = call.arguments&.arguments || []
        return if args.empty?

        options = extract_options(args)
        # :only is an explicit allowlist of actions and is the safe form
        return if options.key?("only")

        has_except = options.key?("except")
        filter_names(args).each do |filter|
          if filter.match?(CSRF_FILTER)
            confidence = has_except ? :medium : :high
            message = if has_except
                        "Use :only instead of :except when skipping #{filter}"
                      else
                        "#{filter} is skipped without :only"
                      end
            warn! @target, self, call.location, message, confidence
          elsif filter.match?(AUTH_FILTER)
            message = if has_except
                        "Use :only instead of :except when skipping #{filter}"
                      else
                        "Authentication filter #{filter} is skipped without :only"
                      end
            warn! @target, self, call.location, message, :medium
          end
        end
      end

      def filter_names(args)
        args.filter_map do |arg|
          case arg
          when Prism::SymbolNode, Prism::StringNode
            arg.unescaped
          end
        end
      end

      def extract_options(args)
        opts = {}
        args.each do |arg|
          next unless arg.is_a?(Prism::HashNode) || arg.is_a?(Prism::KeywordHashNode)

          arg.elements.each do |el|
            next unless el.is_a?(Prism::AssocNode)

            key = case el.key
                  when Prism::SymbolNode, Prism::StringNode then el.key.unescaped
                  end
            opts[key] = el.value if key
          end
        end
        opts
      end
    end
  end
end
