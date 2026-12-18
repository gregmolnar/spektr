require 'tty/option'
require 'json'
module Spektr
  class Cli
    include TTY::Option
    usage do
      program 'Spektr'
      command 'scan'
      desc 'Find vulnerabilities in ruby code'
    end

    argument :root do
      optional
      desc 'Path to application root'
    end

    flag :output_format do
      long '--output_format string'
      desc 'output format: terminal, json, or sarif'
      default 'terminal'
      permit %w[terminal json sarif]
    end

    flag :min_confidence do
      long '--min-confidence string'
      desc 'minimum confidence level to report: low, medium, or high'
      default 'low'
      permit %w[low medium high]
    end

    flag :check do
      long '--check string'
      desc 'run this single check'
    end

    flag :ignore do
      long '--ignore string'
      desc 'comma separated list of fingerprints to ignore'
    end

    flag :debug do
      long '--debug'
      short '-d'
      desc 'output debug logs to STDOUT'
    end

    flag :help do
      short '-h'
      long '--help'
      desc 'Print usage'
    end

    def scan
      if params[:help]
        print help
        exit 0
      elsif !params.valid?
        $stderr.puts params.errors.summary
        exit 2
      else
        ignore = params[:ignore] ? params[:ignore].split(',') : []
        report = Spektr.run(
          params[:root],
          params[:output_format],
          params[:debug],
          params[:check],
          ignore,
          params[:min_confidence]
        )
        exit 2 unless report

        case params[:output_format]
        when 'json'
          puts JSON.pretty_generate(report)
        when 'sarif'
          puts JSON.pretty_generate(Spektr::Sarif.generate(report))
        end
        exit 1 if report[:advisories].any?
      end
    end
  end
end
