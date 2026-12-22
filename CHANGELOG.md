# Change Log

## Unreleased

* New check: `GlobalId` — detects unsigned GlobalID lookups (`GlobalID::Locator.locate`, `locate_many`, `GlobalID.find`, `GlobalID.parse`/`new` + `find`/`model_class`) with user-supplied input (inspired by GHSA-2hfv-m83w-6rr5)

## 1.2.1

* `UnscopedFind`: skip finds authorized via Pundit/ActionPolicy/CanCanCan (`authorize`, `authorize!`, `authorize_resource`, `load_and_authorize_resource`), including `before_action` and helper-method finders when all covered actions authorize the loaded record
* Prefer `Gemfile.lock` over `.ruby-version` when detecting the Ruby version, and avoid false positives in `Ruby2Shell` when only a major.minor version (e.g. `3.4`) is specified

## 1.2.0

* New checks: `SkipBeforeAction`, `Secrets`, `PathnameTraversal`, `SessionManipulation`, `RegexDos`, `Ransack`, and `UnscopedFind` (low confidence)

## 1.1.0

* fix scanning gaps and scan more files
* Rewrite user input tracking
* Keep scanning when a file cannot be parsed or a check fails, and list those errors in the report
* Support HAML 6 templates
* Fix crashes in the XSS and SQL injection checks on calls without arguments
* Rewrite model attribute detection for XSS on top of the taint tracking; treat `to_json` and escaping helpers as safe
* SQL injection: check `joins`, ignore hash, `["sql ?", value]` and permitted params conditions
* SQL injection: check `order`, `reorder`, `pluck` and `pick` (before Rails 6.0), `count_by_sql`, `Arel.sql` and raw SQL on connections (`execute`, `exec_query`, `select_all`, ...); `sanitize_sql*` and `quote` make values safe
* New checks: open redirect, unsafe reflection, dynamic render path, template injection, `send_file` path traversal and dangerous permitted attributes
* Values looked up in constants (`TYPES[params[:type]]`, `TYPES.fetch(...)`) and values checked against an allowlist (`return unless TYPES.include?(...)`) are not user input
* Read the Rails version from `railties`/`actionpack`/`activerecord` when the app does not depend on `rails`, and do not report version-specific vulnerabilities when the version is unknown
* Mass assignment: only report params that were not permitted
* Deserialization: check `YAML.load`, `YAML.unsafe_load` and `Psych`
* Fix crashes in the JSON encoding and JSON entity escape checks
* Follow instance variables and locals into views: parent controllers and concerns, explicit renders, layouts, partials and mailer views
* Follow values into ViewComponent templates, inherited controller actions and templates, `application/` partials, dynamic layouts (`layout :method`, `layout -> { ... }`), `local_assigns` and `before_action { ... }` blocks
* Follow values into more views: implicit actions, Devise and Administrate views, `append_view_path` directories, interpolated partial names, `turbo_stream` partials, `to_partial_path`, nested layouts, `render layout:`, `mail(template_path:)`, Kaminari and public_activity partials
* Scan `.turbo_stream.erb` templates and variants (`show.html+phone.erb`); skip `app/assets`
* `map { ... }` results are tainted by the block's values, not the receiver
* `layout :name` calls the method `name` instead of using it as the layout name
* Scope instance variables in controllers to the action reading them, and follow calls to app classes into their methods
* Fix view directories of multi-word controllers and detection of models that define nested classes
* link_to href: ignore records (`link_to @post`, associations, `[:admin, @post]`) and URLs with a fixed scheme (`"/search?q=#{params[:q]}"`); report variables named like route helpers (`@return_url`)
* link_to href: report model attributes (`link_to "Site", @user.website`) with medium confidence; model methods returning fixed URLs are safe
* New configuration checks: disabled SSL verification, `force_ssl` off in production, insecure session cookie settings, `validates format:` regexes using `^`/`$` instead of `\A`/`\z`, and end-of-life Rails and Ruby versions
* Detect the Ruby version from `.ruby-version`, `Gemfile.lock`, or `.tool-versions` instead of defaulting to 2.7.1 when unknown
* Include `confidence` and warning `type` in JSON and terminal reports
* Add `--min-confidence` CLI flag (`low`, `medium`, `high`) and consistent CI exit codes (`0` clean, `1` findings, `2` invalid usage)
* Add SARIF 2.1.0 output (`--output_format sarif`) for GitHub Code Scanning
* New check: `Ruby2Shell` (CVE-2026-132825) for vulnerable Ruby versions

## 1.0.2

* Remove an accidental `byebug` require that caused scans to fail when development dependencies were not installed
* Avoid false-positive XSS findings for route helpers in block-form `link_to` calls
* Preserve dots in reported paths and stable warning fingerprints when scanning with `.` as the root
* Require `tty-table` 0.10 or newer

## 1.0.1

* various nil handling fixes

## 1.0.0

* Add support for ignoring findings from specific checks with a `# spektr:ignore CHECK_NAME` source comment
* Add File.binread to check

## 0.5.6

* fix nil handling positives
* remove herb from dependencies

## 0.5.5

* fix false positives

## 0.5.4

* more parser fixes

## 0.5.3

* parser fixes

## 0.5.2

* handle nil nodes

## 0.5.1

* fix root scope handling


## 0.5.0

* change parser to Prism

## 0.4.1

* fix core extension eager loading

## 0.4.0

* make XSS check work without a Rails version
* change parent class extraction to support Structs
* fix parsing errors

## 0.3.4

* Relax dependencies, to help with using spektr as a gem
* Fix executable

## 0.3.3

* Remove hard dependency of haml 5

## 0.3.2

* Rescue from lib file parsing errors

* Drop Active Support from dependencies

* Improve Gemspec

## 0.3.0

* Add support to ignore findings

## 0.2.0

* add Slim support
