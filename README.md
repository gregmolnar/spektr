# Spektr

[![Ruby CI](https://github.com/gregmolnar/spektr/actions/workflows/ci.yaml/badge.svg?branch=master)](https://github.com/gregmolnar/spektr/actions/workflows/ci.yaml)

Spektr is a static-code analyser for Ruby On Rails applications to find security issues.

## Installation

Add this line to your application's Gemfile:

```ruby
gem 'spektr'
```

And then execute:

    $ bundle install

Or install it yourself as:

    $ gem install spektr

## Usage

If you are using in your app:

```
spektr
```

If you want to scan an app in another folder:

```
spektr path/to/app
```

To see the available options, you can run `spektr --help`.

### Options

- `--output_format FORMAT` — Output format: `terminal` (default), `json`, or `sarif` (SARIF 2.1.0 for GitHub Code Scanning).
- `--min-confidence LEVEL` — Minimum confidence level to report: `low` (default), `medium`, or `high`.
- `--check NAME` — Run a single check by class name (e.g. `--check Sqli`).
- `--ignore FINGERPRINTS` — Comma-separated list of fingerprints to ignore.
- `-d`, `--debug` — Output debug logs to STDOUT.

### Exit codes

- `0` — Scan completed with no findings meeting `--min-confidence`.
- `1` — One or more findings were reported.
- `2` — Invalid CLI arguments or unknown output format.

### GitHub Code Scanning (SARIF)

```bash
spektr --output_format sarif > spektr.sarif
```

The generated SARIF 2.1.0 file can be uploaded directly with `github/codeql-action/upload-sarif`.

To ignore findings from the command line, use the `--ignore` flag with a comma-separated list of fingerprints from the report.

Findings can also be ignored in source code by placing `# spektr:ignore`, followed by one or more comma-separated check names, on the line immediately above them:

Use the check names shown in the report:

```ruby
# spektr:ignore Arbitrary code execution -- input is validated before this method is called
eval(params[:code])

# spektr:ignore Arbitrary code execution, Dangerous send -- both uses are safe
eval(send(params[:method]))
```

The directive only applies to the named checks on the next line; a directive without a check name has no effect. Keeping a reason after `--` is recommended.

## Checks

### Injection & Code Execution

| Check | Description |
| --- | --- |
| `Sqli` | SQL injection in ActiveRecord queries, `Arel.sql`, and raw connection methods |
| `DynamicFinders` | SQL injection via unsafe `find_by_*` dynamic finders |
| `CommandInjection` | OS command injection in `system`, `exec`, backticks, `IO.popen`, `Open3`, etc. |
| `Evaluation` | Arbitrary code execution via `eval`, `instance_eval`, `class_eval`, `module_eval` |
| `Send` | Dynamic method dispatch with user input (`send`, `public_send`, `__send__`) |
| `UnsafeReflection` | User-controlled `constantize`, `safe_constantize`, `const_get`, or `method` |
| `TemplateInjection` | Server-side template injection via `ERB.new`, `Haml`, `Slim`, or inline `render` |
| `Deserialize` | Unsafe deserialization via `Marshal`, `YAML`/`Psych`, `Oj`, or `CSV` |
| `GlobalId` | Unsigned GlobalID lookups (`GlobalID::Locator.locate`, `locate_many`, `GlobalID.find`, `GlobalID.parse(...).find`) with user input |

### Cross-Site Scripting & Redirects

| Check | Description |
| --- | --- |
| `Xss` | Unescaped user input or model attributes in views (`raw`, `html_safe`) |
| `ContentTagXss` | Unescaped values or attributes in `content_tag` / `tag` |
| `LinkToHref` | Unsafe `href` values in `link_to` (e.g. `javascript:` URLs) |
| `Redirect` | Open redirects via user-controlled `redirect_to` |
| `JsonEntityEscape` | Disabled HTML entity escaping in JSON output |
| `JsonEncoding` | Rails JSON encoding XSS vulnerability (CVE-2015-3226) |
| `I18nXss` | Rails I18n XSS vulnerability (CVE-2013-4491) |

### File Access & Rendering

| Check | Description |
| --- | --- |
| `FileAccess` | Path traversal in file operations (`File.read`, `File.open`, `IO.read`, etc.) |
| `SendFile` | Path traversal in `send_file` |
| `PathnameTraversal` | Path traversal via `Rails.root.join` / `Pathname#join` with user input |
| `Render` | Dynamic template paths in `render` |
| `FileDisclosure` | Static file existence disclosure in older Rails versions |

### Mass Assignment & Authorization

| Check | Description |
| --- | --- |
| `MassAssignment` | Unpermitted `params` or `permit!` passed to model creation/updates |
| `PermitAttributes` | Dangerous or privilege-granting attributes permitted via strong parameters (`admin`, `role`, `account_id`, etc.) |
| `CreateWith` | Strong parameters bypass in `create_with` (CVE-2014-3514) |
| `CsrfSetting` | Controllers disabling `protect_from_forgery` / `skip_forgery_protection` |
| `SkipBeforeAction` | `skip_before_action` / `skip_before_filter` on auth or CSRF filters without `:only` |
| `UnscopedFind` | Unscoped `Model.find(params[:id])` / `find_by(id: ...)` IDOR hint (low confidence) |
| `Ransack` | Unsafe Ransack `< 4.0` queries or overly permissive `ransackable_attributes` / `ransackable_associations` |
| `DefaultRoutes` | Dangerous wildcard/default routes |
| `FilterSkipping` | Default routes filter skipping (CVE-2011-2929) |

### Configuration & Dependencies

| Check | Description |
| --- | --- |
| `SslVerification` | Disabled TLS/SSL certificate verification (`OpenSSL::SSL::VERIFY_NONE`, `ssl_verify: false`, etc.) |
| `ForceSsl` | `config.force_ssl` disabled or missing in production |
| `SessionSettings` | Insecure session cookie settings (`httponly: false`, `secure: false`, `same_site: :none`, disabled `cookies_same_site_protection`) |
| `SessionManipulation` | User input used as a `session[...]` key or merged directly into `session` |
| `Secrets` | Hardcoded API tokens, private keys, and Rails `secret_key_base` / `secret_token` literals |
| `RegexDos` | User input interpolated into regexes or passed to `Regexp.new` / `Regexp.compile` without `Regexp.escape` |
| `CookieSerialization` | Marshal cookie serialization strategy |
| `DetailedExceptions` | Detailed exception pages enabled in production |
| `BasicAuth` | Hardcoded HTTP Basic Authentication passwords |
| `ValidationRegex` | `validates format:` / `validates_format_of` regexes using `^`/`$` instead of `\A`/`\z` |
| `EndOfLife` | End-of-life Rails and Ruby versions |
| `Ruby2Shell` | Ruby remote code execution vulnerability (CVE-2026-132825) |
| `BasicAuthTiming` | Basic auth timing attack (CVE-2015-7576) |
| `Csrf` | CSRF token forgery vulnerability (CVE-2020-8166) |
| `DigestDos` | Digest authentication DoS (CVE-2012-3424) |
| `HeaderDos` | HTTP MIME type header DoS (CVE-2013-6414) |
| `JsonParsing` | Unsafe JSON parsing vulnerabilities (CVE-2013-0333) |

### Railsgoat Example output

![Railgoat example](https://github.com/gregmolnar/spektr/blob/master/railsgoat-example.png)

### False positives

Due to the nature of static-code analysis, Spektr might report false positives. Please report them, so I can try
to tweak the check.


## Development

After checking out the repo, run `bin/setup` to install dependencies. Then, run `rake test` to run the tests. You can also run `bin/console` for an interactive prompt that will allow you to experiment.

To install this gem onto your local machine, run `bundle exec rake install`. To release a new version, update the version number in `version.rb`, and then run `bundle exec rake release`, which will create a git tag for the version, push git commits and tags, and push the `.gem` file to [rubygems.org](https://rubygems.org).

## Contributing

Bug reports and pull requests are welcome on GitHub at https://github.com/gregmolnar/spektr. This project is intended to be a safe, welcoming space for collaboration, and contributors are expected to adhere to the [code of conduct](https://github.com/gregmolnar/spektr/blob/master/CODE_OF_CONDUCT.md).


## License

The gem is available as open source under the terms described in the [licence](https://github.com/gregmolnar/spektr/blob/master/LICENSE.txt). Non-commercial use is free of charge, to obtain a commercial licence, contact us at info[at]spektr-security.com.
If you want a manual security review of your Rails app, Spektr is maintained by [Spektr Security](https://spektr-security.com/rails-security/), a Rails penetration testing consultancy.


## Code of Conduct

Everyone interacting in the Spektr project's codebases, issue trackers, chat rooms and mailing lists is expected to follow the [code of conduct](https://github.com/gregmolnar/spektr/blob/master/CODE_OF_CONDUCT.md).

## FAQ

### I use Spektr in my closed-source paid product making millions of dollars, is that non-commercial use?

Yes, this is perfectly fine without obtaining a licence. You can however donate to the development here on Github.

### I want to use Spektr in my automated code analyser SaaS, do I need a commercial licence?

Yes, please get in touch at info[at]spektr-security.com and we will work something out.

### I am a penetration tester and I'd like to use Spektr to audit on a paid engagement. Do I need a commercial licence?

No. You are free to use it for that purpose, happy bug hunting!
