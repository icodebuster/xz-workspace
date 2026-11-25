# Writes summary.md for one bin/security run, from whichever reports that run
# produced, and prints it. Run by bin/security; by hand:
#
#   ruby security_summary.rb reports/security/<run>
#
# Never prints a secret: Gitleaks runs with --redact, and only its rule, file,
# line, commit and date are read here.
require "json"

RUN = ARGV.fetch(0) { abort "usage: ruby security_summary.rb RUN_DIR" }
LIMIT = 15 # detail lines per tool

def read_lines(name)
  path = File.join(RUN, name)
  File.exist?(path) ? File.readlines(path, chomp: true).reject(&:empty?) : []
end

def report(name)
  path = File.join(RUN, name)
  File.exist?(path) ? JSON.parse(File.read(path)) : nil
rescue JSON::ParserError
  nil
end

def tally(values, order)
  values.map { |v| v.to_s.capitalize }.tally
        .sort_by { |k, _| order.index(k) || order.size }
        .map { |k, n| "#{n} #{k.downcase}" }.join(", ")
end

def plural(n, word, many = "#{word}s") = "#{n} #{n == 1 ? word : many}"

def more(list) = list.size > LIMIT ? ["- … and #{list.size - LIMIT} more (see the full report)"] : []

def cvss_label(score)
  s = score.to_f
  return "unknown" if score.to_s.empty?
  s >= 9 ? "critical" : s >= 7 ? "high" : s >= 4 ? "medium" : "low"
end

# Each returns [tool name, one-line result, detail lines].

def brakeman
  r = report("brakeman.json") or return
  warnings = r["warnings"].to_a.sort_by { |w| %w[High Medium Weak].index(w["confidence"]) || 3 }
  ignored = r["ignored_warnings"].to_a.size
  line = warnings.empty? ? "No warnings" : "#{plural(warnings.size, "warning")} (#{tally(warnings.map { _1["confidence"] }, %w[High Medium Weak])} confidence)"
  line += ", #{ignored} ignored in config/brakeman.ignore" if ignored.positive?
  line += ", #{plural(r["errors"].size, "file")} it couldn't parse" if r["errors"].to_a.any?
  details = warnings.first(LIMIT).map do |w|
    "- **#{w["confidence"]}** #{w["warning_type"]}: `#{w["file"]}:#{w["line"]}`. #{w["message"]}"
  end + more(warnings)
  if ignored.positive?
    kinds = r["ignored_warnings"].map { _1["warning_type"] }.tally.sort_by { -_2 }.map { |k, n| "#{n} #{k}" }.join(", ")
    details << "" if details.any?
    details += ["Marked as ignored in Axis-ERP's config/brakeman.ignore (each with Simon's note in `brakeman.html`, \"Ignored Warnings\"): #{kinds}"]
  end
  ["Brakeman #{r.dig("scan_info", "brakeman_version")}", line, details]
end

def bundler_audit
  r = report("bundler-audit.json") or return
  gems = r["results"].to_a.select { _1["type"] == "unpatched_gem" }
  insecure = r["results"].to_a.select { _1["type"] == "insecure_source" }
  line = gems.empty? ? "No known vulnerable gems" :
    "#{plural(gems.size, "advisory")} in #{plural(gems.map { _1.dig("gem", "name") }.uniq.size, "gem")} (#{tally(gems.map { _1.dig("advisory", "criticality") || "unknown" }, %w[Critical High Medium Low Unknown])})"
  line = line.sub("advisorys", "advisories")
  line += ", #{plural(insecure.size, "insecure gem source")}" if insecure.any?
  details = gems.first(LIMIT).map do |g|
    a = g["advisory"]
    fixed = a["patched_versions"].to_a.join(", ")
    "- `#{g.dig("gem", "name")} #{g.dig("gem", "version")}`: #{a["id"]} #{a["title"]} (#{a["criticality"] || "unknown"}). Fixed in: #{fixed.empty? ? "no fix yet" : fixed}"
  end
  ["bundler-audit #{r["version"]}", line, details + more(gems)]
end

def osv
  r = report("osv.json") or return
  found = r["results"].to_a.flat_map { _1["packages"].to_a }
                     .flat_map { |p| p["groups"].to_a.map { |g| [p["package"], g] } }
  line = found.empty? ? "No known vulnerable gems" :
    "#{plural(found.size, "vulnerability")} in #{plural(found.map { _1[0]["name"] }.uniq.size, "gem")} (#{tally(found.map { cvss_label(_1[1]["max_severity"]) }, %w[Critical High Medium Low Unknown])})"
  line = line.sub("vulnerabilitys", "vulnerabilities")
  details = found.first(LIMIT).map do |pkg, g|
    ids = (g["aliases"].to_a.grep(/^CVE-/) + g["ids"].to_a).uniq.first(3).join(", ")
    "- `#{pkg["name"]} #{pkg["version"]}`: #{ids} (#{cvss_label(g["max_severity"])}#{g["max_severity"].to_s.empty? ? "" : ", CVSS #{g["max_severity"]}"})"
  end
  ["OSV-Scanner", line, details + more(found)]
end

def gitleaks
  r = report("gitleaks.json") or return
  line = r.empty? ? "No secrets found in git history" :
    "#{plural(r.size, "possible secret")} in #{plural(r.map { _1["File"] }.uniq.size, "file")} (#{r.map { _1["RuleID"] }.tally.map { |k, n| "#{n} #{k}" }.join(", ")})"
  details = r.first(LIMIT).map do |f|
    "- #{f["RuleID"]}: `#{f["File"]}:#{f["StartLine"]}`, commit #{f["Commit"].to_s[0, 8]} (#{f["Date"].to_s[0, 10]})"
  end + more(r)
  if r.any?
    details += ["", "Values are redacted. Look at each line in its commit (git -C Axis-ERP show <commit>:<file>). " \
                    "A real secret stays exposed in git history even after it's deleted, so it needs replacing, not just removing."]
  end
  ["Gitleaks", line, details]
end

def semgrep
  r = report("semgrep.json") or return
  results = r["results"].to_a
  by_rule = results.group_by { _1["check_id"] }.sort_by { |_, list| -list.size }
  order = %w[Critical Error High Warning Medium Low Info]
  line = results.empty? ? "No findings" : "#{plural(results.size, "finding")} from #{plural(by_rule.size, "rule")} (#{tally(results.map { _1.dig("extra", "severity") }, order)})"
  partly = r["errors"].to_a.map { _1["path"] || _1.dig("spans", 0, "file") }.compact.uniq
  line += ", #{plural(partly.size, "file")} only partly parsed" if partly.any?
  details = by_rule.first(LIMIT).map do |rule, list|
    first = list.first
    "- `#{rule.split(".").last}` (#{first.dig("extra", "severity").to_s.downcase}) x#{list.size}: first at `#{first["path"]}:#{first.dig("start", "line")}`"
  end
  ["Semgrep #{r["version"]}".strip, line, details + more(by_rule)]
end

# Where a non-Debian package in the image came from, from its file path.
def found_in(match)
  path = match.dig("artifact", "locations", 0, "path").to_s
  return "Ruby's built-in copy" if path.include?("/specifications/default/")
  gem = path[%r{/gems/([a-z0-9_-]+?)-\d[^/]*/}, 1]
  gem ? "inside the #{gem} gem" : nil
end

def version(text) = (Gem::Version.new(text.to_s.sub(/\A(go|v)/, "")) rescue nil)

# The lowest version that fixes every one of these vulnerabilities: for each,
# its smallest fix above the current version; then the highest of those.
def upgrade_to(current, vulns)
  now = version(current)
  picks = vulns.filter_map do |m|
    fixes = m.dig("vulnerability", "fix", "versions").to_a.filter_map { |v| (g = version(v)) && [v, g] }
    above = now ? fixes.select { _2 > now } : fixes
    (above.empty? ? fixes : above).min_by(&:last)
  end
  picks.size == vulns.size ? picks.max_by(&:last)&.first : nil
end

def grype
  r = report("grype.json") or return
  # Debian splits one source (curl) into several packages (curl, libcurl4t64,
  # ...) that share every vulnerability, so count each once per source.
  source = ->(m) { m.dig("artifact", "upstreams", 0, "name") || m.dig("artifact", "name") }
  vulns = r["matches"].to_a.uniq { [_1.dig("vulnerability", "id"), source.(_1)] }
  order = %w[Critical High Medium Low Negligible Unknown]
  fixed = ->(m) { m.dig("vulnerability", "fix", "state") == "fixed" }
  sev = ->(list, s) { list.count { _1.dig("vulnerability", "severity") == s } }
  packages = vulns.group_by(&source)
  line = vulns.empty? ? "No known vulnerabilities" :
    "#{plural(vulns.size, "vulnerability")} in #{plural(packages.size, "package")} (#{tally(vulns.map { _1.dig("vulnerability", "severity") }, order)}); #{vulns.count(&fixed)} have a fix"
  line = line.sub("vulnerabilitys", "vulnerabilities")

  worth = packages.select { |_, list| list.any?(&fixed) || sev.(list, "Critical") + sev.(list, "High") > 0 }
                  .sort_by { |_, list| [list.any?(&fixed) ? 0 : 1, -sev.(list, "Critical"), -sev.(list, "High")] }
  details = worth.first(LIMIT).map do |name, list|
    m = list.first
    where = m.dig("artifact", "type") == "deb" ? "Debian package" : [m.dig("artifact", "type"), found_in(m)].compact.join(", ")
    counts = [("#{sev.(list, "Critical")} critical" if sev.(list, "Critical") > 0), ("#{sev.(list, "High")} high" if sev.(list, "High") > 0)].compact
    counts << plural(list.size, "in all") if counts.empty?
    fixes = list.select(&fixed)
    target = upgrade_to(m.dig("artifact", "version"), fixes)
    fix = if fixes.empty? then "no fix yet"
          elsif target then "#{fixes.size} fixed by #{target} or later"
          else "#{plural(fixes.size, "has a fix", "have a fix")}"
          end
    "- `#{name} #{m.dig("artifact", "version")}` (#{where}): #{counts.join(", ")}; #{fix}"
  end
  if details.any?
    details.unshift("Packages with a fix first, then by critical and high count:")
    details += more(worth)
    details += ["", "Most Debian findings have no fix yet (or Debian won't fix them); they clear when Debian ships an update and the image is rebuilt. " \
                    "Full list: `grype.txt`."]
  end
  ["Grype #{r.dig("descriptor", "version")}".strip, line, details]
end

def zap
  r = report("zap.json") or return
  alerts = r["site"].to_a.flat_map { _1["alerts"].to_a }
  risk = { "3" => "High", "2" => "Medium", "1" => "Low", "0" => "Informational" }
  alerts = alerts.sort_by { -_1["riskcode"].to_i }
  line = alerts.empty? ? "No alerts" : "#{plural(alerts.size, "alert type")} (#{tally(alerts.map { risk[_1["riskcode"]] }, %w[High Medium Low Informational])})"
  details = alerts.first(LIMIT).map { "- **#{risk[_1["riskcode"]]}** #{_1["name"] || _1["alert"]} (#{plural(_1["count"].to_i, "place")})" }
  ["ZAP #{r["@version"]}".strip, line, details + more(alerts)]
end

CHECKS = [
  ["brakeman", "Rails code security", :brakeman, "brakeman.html"],
  ["semgrep", "Code patterns", :semgrep, "semgrep.json"],
  ["bundler-audit", "Gems (Ruby Advisory Database)", :bundler_audit, "bundler-audit.json"],
  ["osv", "Gems (OSV and GitHub advisories)", :osv, "osv.json"],
  ["gitleaks", "Secrets in git history", :gitleaks, "gitleaks.json"],
  ["image-build", "Docker image build", nil, "image-build.log"],
  ["syft", "Docker image contents (SBOM)", nil, "sbom.cdx.json"],
  ["grype", "Docker image vulnerabilities", :grype, "grype.json"],
  ["zap", "Running app (passive)", :zap, "zap.html"],
].freeze

meta = read_lines("run.txt").to_h { _1.split("=", 2) }
steps = read_lines("steps.txt").to_h { _1.split(" ", 2) }

out = ["# Axis security scan, #{meta["started"]}", ""]
out << "Axis-ERP `#{meta["commit"]}`" if meta["commit"]
out << "Target: #{meta["web_target"]}" if meta["web_target"]
out += ["", "| Check | Tool | Result | Full report |", "|---|---|---|---|"]
sections = []
CHECKS.each do |name, label, fn, file|
  next unless steps.key?(name)
  if steps[name] != "ok"
    out << "| #{label} | | **Failed**, see `#{name}.log` | `#{name}.log` |"
    next
  end
  if fn.nil?
    out << "| #{label} | | Done | `#{file}` |"
    next
  end
  tool, line, details = send(fn)
  out << "| #{label} | #{tool} | #{line} | `#{file}` |"
  sections += ["", "## #{label}", "", *details] if details.any?
end
out += sections
out += ["", "Folder: #{File.expand_path(RUN)}"]

File.write(File.join(RUN, "summary.md"), out.join("\n") + "\n")
puts out
