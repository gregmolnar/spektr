# Change Log

## Unreleased

* fix scanning gaps and scan more files
* Rewrite user input tracking
* Keep scanning when a file cannot be parsed or a check fails, and list those errors in the report
* Support HAML 6 templates
* Fix crashes in the XSS and SQL injection checks on calls without arguments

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
