# Saves what SonarQube knows about Axis now into reports/sonar.json, so other
# tools (the SonarQube page of ../Axis-UI-Testing, for one) can read it without
# the token. Run by bin/sonar (export, and at the end of every scan):
#
#   SONAR_TOKEN=... ruby sonar_export.rb HOST PROJECT_KEY AXIS_DIR REPORTS_DIR
#
# The token comes from the environment bin/sonar loads from .env.sonar, never
# from the command line: SONAR_READ_TOKEN if it is set (a user token, which may
# read everything), else SONAR_TOKEN (the analysis token, which may not read the
# hotspots, the past analyses or the history; those are then left out and named
# in "unreadable"). Only reads from SonarQube (GET requests). Who wrote a line of
# code (author, assignee) is left out of the file.
#
# Also appends one line per new analysis to reports/sonar-history.jsonl (the gate
# and the main measures), so a trend can be drawn without reading SonarQube's own
# history, and includes reports/sonar-scan.txt (what bin/sonar scan last scanned).
require "json"
require "net/http"
require "uri"
require "time"
require "shellwords"

HOST, KEY, AXIS, REPORTS = ARGV
abort "usage: ruby sonar_export.rb HOST PROJECT_KEY AXIS_DIR REPORTS_DIR" unless REPORTS
TOKEN = ENV["SONAR_READ_TOKEN"].to_s.empty? ? ENV["SONAR_TOKEN"].to_s : ENV["SONAR_READ_TOKEN"].to_s
abort "No SONAR_TOKEN in the environment (bin/sonar loads it from .env.sonar)." if TOKEN.empty?
$stdout.sync = true # in order with the warnings, when bin/sonar is followed from a page
PAGE = 500
MAX = 10_000 # SonarQube returns at most this many results of one search

# Parts this token may not read (a project analysis token can send scans but not
# read everything): each is noted in the file instead of stopping the export.
class Refused < StandardError; end
UNREADABLE = []

def get(path, params = {})
  uri = URI("#{HOST}#{path}")
  uri.query = URI.encode_www_form(params) unless params.empty?
  req = Net::HTTP::Get.new(uri)
  req.basic_auth(TOKEN, "")
  res = Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https", open_timeout: 10, read_timeout: 120) { |h| h.request(req) }
  case res
  when Net::HTTPSuccess then JSON.parse(res.body)
  when Net::HTTPUnauthorized
    abort "SonarQube refused the token in .env.sonar (HTTP 401): it may be revoked. bin/sonar setup makes a new one."
  when Net::HTTPForbidden
    raise Refused, path
  else
    abort "SonarQube answered HTTP #{res.code} for #{path}: #{res.body.to_s[0, 300]}"
  end
end

# Every page of a search, up to MAX results. Returns [items, last response, total].
def all_pages(path, params, key)
  items = []
  page = 1
  last = nil
  loop do
    last = get(path, params.merge(p: page, ps: PAGE))
    batch = last[key] || []
    items.concat(batch)
    yield last if block_given?
    total = last.dig("paging", "total") || last["total"] || items.size
    break if batch.empty? || items.size >= total || page * PAGE >= MAX
    page += 1
  end
  [items, last, (last.dig("paging", "total") || last["total"] || items.size)]
end

# The result of a request, or fallback when this token may not read it.
def readable(fallback)
  yield
rescue Refused => e
  UNREADABLE << e.message
  warn "! The token in .env.sonar may not read #{e.message}; left out."
  fallback
end

def drop_people(list) = list.map { |x| x.reject { |k, _| %w[author assignee].include?(k) } }

puts "→ Reading the results from SonarQube …"
server = (get("/api/server/version") rescue nil) || (get("/api/system/status")["version"] rescue nil)

# Only metrics this server knows: asking for an unknown one fails the whole request.
known = readable([[]]) { all_pages("/api/metrics/search", {}, "metrics") }.first.to_h { |m| [m["key"], m] }
WANTED = %w[
  alert_status ncloc lines files coverage line_coverage branch_coverage uncovered_lines lines_to_cover
  duplicated_lines_density duplicated_blocks
  bugs vulnerabilities code_smells security_hotspots security_hotspots_reviewed
  reliability_rating security_rating sqale_rating security_review_rating sqale_index
  software_quality_reliability_issues software_quality_security_issues software_quality_maintainability_issues
  software_quality_reliability_rating software_quality_security_rating software_quality_maintainability_rating
  software_quality_blocker_issues software_quality_high_issues software_quality_medium_issues software_quality_low_issues software_quality_info_issues
  new_coverage new_lines new_violations new_duplicated_lines_density new_security_hotspots new_bugs new_vulnerabilities new_code_smells
  new_software_quality_reliability_issues new_software_quality_security_issues new_software_quality_maintainability_issues
  new_reliability_rating new_security_rating new_maintainability_rating new_security_review_rating
].select { known.key?(_1) }
measures = readable({}) { get("/api/measures/component", component: KEY, metricKeys: WANTED.join(","), additionalFields: "period") }
gate = readable(nil) { get("/api/qualitygates/project_status", projectKey: KEY)["projectStatus"] }
component = readable({}) { get("/api/components/show", component: KEY)["component"] || {} }
analyses = readable([]) { get("/api/project_analyses/search", project: KEY, ps: 30)["analyses"] || [] }
history_keys = %w[coverage ncloc duplicated_lines_density software_quality_security_issues software_quality_reliability_issues software_quality_maintainability_issues security_hotspots bugs vulnerabilities code_smells].select { known.key?(_1) }
history = history_keys.empty? ? [] : readable([]) { get("/api/measures/search_history", component: KEY, metrics: history_keys.join(","), ps: 1000)["measures"] }

rules = {}
issues, _, issue_total = readable([[], nil, nil]) { all_pages("/api/issues/search", { components: KEY, issueStatuses: "OPEN,CONFIRMED", additionalFields: "rules", s: "SEVERITY", asc: "false" }, "issues") do |page|
  (page["rules"] || []).each { |r| rules[r["key"]] = r.slice("key", "name", "lang", "langName", "type") }
end }
hotspots, _, hotspot_total = readable([[], nil, nil]) { all_pages("/api/hotspots/search", { project: KEY, status: "TO_REVIEW" }, "hotspots") }

# The tests of the last test run (bin/sonar keeps their output in reports/tests.log).
def tests_from(file)
  return nil unless File.exist?(file)
  text = File.read(file, encoding: "UTF-8").scrub
  summary = text.scan(/(\d+) runs, (\d+) assertions, (\d+) failures, (\d+) errors, (\d+) skips/).last
  failed = text.scan(/^(Failure|Error):\n(\S+?)(?: \[([^\]]+)\])?:\n(.*)$/).map do |kind, name, where, first|
    { "kind" => kind.downcase, "name" => name, "where" => where, "message" => first.strip[0, 300] }
  end.uniq { _1["name"] }
  # SimpleCov: "Line coverage: 34762 / 37622 (92.39%)" (older ones: "Line Coverage: 92.39%").
  coverage = text[/Line coverage:[^\n]*?([\d.]+)%/i, 1]
  {
    "at" => File.mtime(file).iso8601,
    "runs" => summary&.at(0)&.to_i, "assertions" => summary&.at(1)&.to_i, "failures" => summary&.at(2)&.to_i,
    "errors" => summary&.at(3)&.to_i, "skips" => summary&.at(4)&.to_i, "line_coverage" => coverage&.to_f,
    "failed" => failed.first(100),
  }
end

# What bin/sonar scan last scanned: started, commit, options.
scan = File.exist?(File.join(REPORTS, "sonar-scan.txt")) ? File.readlines(File.join(REPORTS, "sonar-scan.txt"), chomp: true).reject(&:empty?).to_h { _1.split("=", 2) } : nil

# The last analysis's task, from the id the scanner leaves behind: the analysis
# token may read it (the scanner waits on it), so its date is known either way.
task_id = (File.read(File.join(REPORTS, "scannerwork", "report-task.txt"))[/^ceTaskId=(\S+)/, 1] rescue nil)
task = task_id && readable(nil) { get("/api/ce/task", id: task_id)["task"] }

revision = analyses.first && analyses.first["revision"]
commit = revision && `git -C #{AXIS.shellescape} log -1 --format='%h (%ad) %s' --date=short #{revision.shellescape} 2>/dev/null`.strip

out = {
  "exported_at" => Time.now.iso8601,
  "host" => HOST,
  "project" => KEY,
  "server_version" => server.is_a?(String) ? server : nil,
  "analysis" => analyses.first,
  "analysis_date" => component["analysisDate"] || analyses.first&.dig("date") || task&.dig("executedAt") || scan&.dig("at"),
  "commit" => commit.to_s.empty? ? scan&.dig("commit") : commit,
  "scan" => scan,
  "analyses" => analyses,
  "gate" => gate,
  "period" => measures.dig("period") || measures.dig("component", "period"),
  "metrics" => WANTED.to_h { |k| [k, known[k].slice("name", "type", "domain", "description")] },
  "measures" => measures.dig("component", "measures") || [],
  "history" => history,
  "issues" => drop_people(issues),
  "issue_total" => issue_total,
  "rules" => rules.values,
  "hotspots" => drop_people(hotspots),
  "hotspot_total" => hotspot_total,
  "tests" => tests_from(File.join(REPORTS, "tests.log")),
  "unreadable" => UNREADABLE,
}
# One line per analysis in reports/sonar-history.jsonl: a new line only when the
# analysis is newer than the last line's (exporting twice adds nothing).
HISTORY_METRICS = %w[alert_status coverage ncloc duplicated_lines_density software_quality_security_issues software_quality_reliability_issues software_quality_maintainability_issues security_hotspots new_violations]
history_file = File.join(REPORTS, "sonar-history.jsonl")
at = out["analysis_date"]
if at
  last = (JSON.parse(File.readlines(history_file).last) rescue nil) if File.exist?(history_file)
  if last.nil? || Time.parse(last["at"]) < Time.parse(at)
    values = out["measures"].select { HISTORY_METRICS.include?(_1["metric"]) }.to_h { [_1["metric"], _1["value"]] }
    line = { "at" => at, "exported_at" => out["exported_at"], "gate" => out.dig("gate", "status"), "commit" => scan && scan["commit"], "issues" => issue_total, "measures" => values }
    File.open(history_file, "a") { _1.puts(JSON.generate(line)) }
  end
end

file = File.join(REPORTS, "sonar.json")
File.write("#{file}.tmp", JSON.generate(out))
File.rename("#{file}.tmp", file)
puts "→ Saved #{issues.size} of #{issue_total || 0} open issues and #{hotspots.size} hotspots to review in #{file}"
puts "! Not readable with this token: #{UNREADABLE.join(", ")}. A user token can read them (see Axis-Sonar's README)." if UNREADABLE.any?
