module Spektr
  class Checks
    # Detects hardcoded secrets, API tokens, private keys, and Rails secret_key_base /
    # secret_token literals in source code.
    class Secrets < Base
      TOKEN_PATTERNS = [
        ["AWS access key", /\A(?:AKIA|ASIA)[0-9A-Z]{16}\z/],
        ["GitHub token", /\A(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9_]{36,}\z/],
        ["GitHub token", /\Agithub_pat_[A-Za-z0-9_]{22,}\z/],
        ["Stripe live key", /\A(?:sk|rk)_live_[A-Za-z0-9]{16,}\z/],
        ["Slack token", /\Axox[baprs]-[0-9A-Za-z-]{10,}\z/],
        ["API secret key", /\Ask-(?:proj-|ant-api\d+-)[A-Za-z0-9_-]{20,}\z/],
        ["Private key", /-----BEGIN (?:RSA |EC |DSA |OPENSSH |PGP )?PRIVATE KEY-----/]
      ].freeze

      SECRET_SETTERS = %i[secret_key_base= secret_token=].freeze
      SECRET_CONSTANT = /(?:SECRET|API_KEY|API_SECRET|ACCESS_KEY|PRIVATE_KEY|AUTH_TOKEN|ACCESS_TOKEN|PASSWORD|PASSWD|SIGNING_KEY)\z/i
      PLACEHOLDER = /\A(?:change[_-]?me|replace[_-]?me|your[_-]?|example|dummy|placeholder|secret|test|dev|x{6,}|0{6,}|123456)/i

      def initialize(app, target)
        super
        @name = "Hardcoded Secret"
        @type = "Secret"
        @targets = [
          "Spektr::Targets::Base",
          "Spektr::Targets::Controller",
          "Spektr::Targets::Model",
          "Spektr::Targets::Config"
        ]
      end

      def run
        return unless super
        return unless @target.ast

        walk(@target.ast.value)
      end

      private

      def walk(node)
        return if node.nil?

        case node
        when Prism::CallNode
          check_call(node)
        when Prism::ConstantWriteNode
          check_constant(node)
        when Prism::StringNode
          check_string(node)
        end

        node.compact_child_nodes.each { |child| walk(child) }
      end

      def check_call(call)
        return unless SECRET_SETTERS.include?(call.name)

        arg = call.arguments&.arguments&.first
        return unless arg.is_a?(Prism::StringNode)

        value = arg.unescaped
        return unless looks_like_secret?(value)

        warn! @target, self, call.location, "Hardcoded #{call.name.to_s.delete_suffix('=')} in source code", :high
      end

      def check_constant(node)
        return unless node.name.to_s.match?(SECRET_CONSTANT)
        return unless node.value.is_a?(Prism::StringNode)

        value = node.value.unescaped
        return if TOKEN_PATTERNS.any? { |_, pattern| value.match?(pattern) }
        return unless looks_like_secret?(value)

        warn! @target, self, node.location, "Hardcoded secret in constant #{node.name}", :medium
      end

      def check_string(node)
        value = node.unescaped
        return if value.length < 16

        TOKEN_PATTERNS.each do |label, pattern|
          if value.match?(pattern)
            warn! @target, self, node.location, "Hardcoded #{label} in source code", :high
            return
          end
        end
      end

      def looks_like_secret?(value)
        return false if value.length < 16
        return false if value.include?(" ") || value.include?("\n")
        return false if value.match?(PLACEHOLDER)
        return false if value.chars.uniq.size < 5

        true
      end
    end
  end
end
