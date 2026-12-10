# Security Policy

## Reporting a Vulnerability

Please do not report security vulnerabilities through public GitHub issues, pull requests or discussions.

Instead, report them privately through one of the following channels:

- [GitHub private vulnerability reporting](https://github.com/ruby/json/security/advisories/new) (preferred).
- The [Ruby HackerOne program](https://hackerone.com/ruby), which covers the `json` gem as a default gem of Ruby.

Please include:

- The `json` version and Ruby implementation (CRuby, JRuby, TruffleRuby) and version.
- A minimal reproduction script or JSON document.
- The impact you believe the issue has (memory corruption, denial of service, information disclosure, etc).

Keep reports short and to the point. If you use AI tools or agents to find or write up an issue,
tame them down: verify the issue yourself, include a working reproduction, and strip out
speculative impact analysis, boilerplate and long write-ups. A few lines and a script that
demonstrates the problem are far more useful than pages of generated text.

## Supported Versions

Security fixes target the latest release. Backports to older release series are decided
on a case-by-case basis.

Users are strongly encouraged to upgrade to the latest release.

## Scope

The following are considered out of scope and will be handled as regular bug fixes:

- Issues that require attacker controlled parser or generator options. When parsing or
  serializing untrusted input, these options should never be user controlled:

  ```ruby
  # Dangerous, DO NOT DO THIS.
  JSON.generate(params[:data], params[:options])
  ```

- Risks already documented, such as options flagged as unsafe in the
  [parsing](https://docs.ruby-lang.org/en/master/JSON.html#module-JSON-label-Parsing+Options)
  or [generating](https://docs.ruby-lang.org/en/master/JSON.html#module-JSON-label-Generating+Options)
  options documentation.
- Deeply nested documents rejected by `max_nesting`, or resource consumption proportional
  to the size of the input document.
- Issues that require calling `JSON.load` or `JSON.unsafe_load` with `create_additions`
  on untrusted input in versions prior to `3.0.0`. This behavior is documented as unsafe,
  has emitted deprecation warnings since `2.8.0`, and the option was removed in `3.0.0`.
