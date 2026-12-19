module Spektr
  class Checks
    # Detects unsafe Ransack usage:
    # - Ransack < 4.0 calls with user input (all attributes/associations searchable by default)
    # - Overly permissive ransackable_attributes / ransackable_associations definitions
    class Ransack < Base
      PERMISSIVE_METHODS = %i[
        column_names
        attribute_names
        authorizable_ransackable_attributes
        authorizable_ransackable_associations
      ].freeze

      def initialize(app, target)
        super
        @name = "Unsafe Ransack"
        @type = "Information Disclosure"
        @targets = ["Spektr::Targets::Controller", "Spektr::Targets::Model", "Spektr::Targets::Base"]
      end

      def run
        return unless super

        check_ransackable_allowlists
        check_legacy_ransack_calls
      end

      private

      def check_ransackable_allowlists
        @target.methods.each do |definition|
          next unless %i[ransackable_attributes ransackable_associations].include?(definition.name)

          body = last_expression(definition.body)
          next unless body.is_a?(Prism::CallNode) && PERMISSIVE_METHODS.include?(body.name)

          warn!(
            @target,
            self,
            definition.location,
            "Overly permissive #{definition.name} exposes all columns or associations to Ransack queries",
            :medium
          )
        end
      end

      def check_legacy_ransack_calls
        version = ransack_version
        return unless version && version < Gem::Version.new("4.0.0")

        @target.find_calls(:ransack).each do |call|
          arg = call.arguments&.arguments&.first
          next unless arg && user_input?(arg)

          warn!(
            @target,
            self,
            call.location,
            "Ransack #{version} exposes all model attributes and associations by default; upgrade to Ransack 4+ or restrict ransackable_attributes",
            :medium
          )
        end
      end

      def ransack_version
        spec = @app.gem_specs&.find { |s| s.name == "ransack" }
        spec && Gem::Version.new(spec.version)
      end
    end
  end
end
