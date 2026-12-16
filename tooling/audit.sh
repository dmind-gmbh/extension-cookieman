#!/bin/sh
# Usage: tooling/audit.sh [-h|--help] [--filter=(new|ignored)] [--default=<argument> ...] [composer] [nodejs]
#                         [<lock file> ...]
#
# Audits the lock files of composer and Node.js (the ecosystems). Without an
# ecosystem or a lock file, it audits the --default arguments, else composer
# and nodejs.
#   composer          each composer.lock and vendor-bin/*/composer.lock that git
#                     tracks
#   nodejs            each yarn.lock and package-lock.json that git tracks
#   <lock file>       a composer.lock, yarn.lock or package-lock.json; its name
#                     tells its ecosystem
#   --default=<argument>
#                     an ecosystem or a lock file to audit when no other is
#                     given. A composer script names its own with it: composer
#                     appends the arguments of the caller, and they replace them
#   --filter=new      shows only what is not ignored, --filter=ignored only what
#                     is ignored; the summary counts all
#   -h, --help        shows this text
#
# It fails on an advisory that extra.ci.allow-failure-parts.<ecosystem>.advisories
# of the composer.json in the current directory does not list. An entry matches
# any ID of an advisory (for example PKSA, CVE or GHSA). It also fails on an
# abandoned package that extra.ci.allow-failure-parts.<ecosystem>.abandoned does
# not list by name. composer audit reports abandoned packages. For npm, the
# deprecated packages of package-lock.json count as abandoned. yarn.lock has no
# such data.
#
# composer audit can ignore advisories only in the root composer.json, not in
# vendor-bin/*. yarn 1 and npm audit cannot ignore them at all. So this script
# reads the JSON reports and decides itself. It prints one report per
# ecosystem for all its lock files: one line per advisory, grouped by package,
# the oldest first. The first column shows "(ignored)", else the date. A
# summary at the end counts the new and the ignored advisories. Colours come
# for a terminal and GitHub Actions; FORCE_COLOR turns them on for any output,
# NO_COLOR off. Long lines wrap at the width of the terminal; without a
# terminal, at COLUMNS if it is set (DDEV sets it for its hooks). The messages
# of composer, yarn and npm on stderr show only for an audit that stays
# incomplete after its retries.
#
# Exit status: 0 if nothing is new, 1 if an advisory or an abandoned package is
# not ignored or an audit is incomplete, 2 for a wrong argument or when git
# cannot list the lock files that it tracks.
set -eu

usage='Usage: tooling/audit.sh [-h|--help] [--filter=(new|ignored)] [--default=<argument> ...] [composer] [nodejs] [<lock file> ...]'
# An ecosystem that an argument names gets a report, also without lock files.
composer=false composerLocks=''
nodejs=false nodejsLocks=''
# Sets $files to the files that git tracks. git fails without a work tree, for example in a git worktree inside a
# DDEV container: its .git file holds a path of the host.
trackedFiles() {
    if ! files=$(git ls-files -- "$@" 2>&1); then
        echo "ERROR: git cannot list the lock files that it tracks: $files" >&2
        echo "Give the lock files as arguments, for example: tooling/audit.sh composer.lock" >&2
        exit 2
    fi
}
addComposer() {
    composer=true
    trackedFiles composer.lock 'vendor-bin/*/composer.lock'
    composerLocks="$composerLocks $files"
}
addNodejs() {
    nodejs=true
    trackedFiles ':(glob)**/yarn.lock' ':(glob)**/package-lock.json'
    nodejsLocks="$nodejsLocks $files"
}
# An ecosystem or a lock file.
addArgument() {
    case $1 in
        composer) addComposer ;;
        nodejs) addNodejs ;;
        composer.lock|*/composer.lock) composer=true composerLocks="$composerLocks $1" ;;
        yarn.lock|*/yarn.lock|package-lock.json|*/package-lock.json) nodejs=true nodejsLocks="$nodejsLocks $1" ;;
        *)
            echo "ERROR: $1 is no option, no ecosystem (composer, nodejs) and no lock file"
            echo "$usage"
            exit 2 ;;
    esac
}
filter=''
defaults=''
for argument in "$@"; do
    case $argument in
        # The comment at the top of this file.
        -h|--help) sed --quiet '2,/^set -eu$/ s/^# \{0,1\}//p' "$0"; exit 0 ;;
        --filter=new|--filter=ignored) filter=${argument#--filter=} ;;
        --default=*) defaults="$defaults ${argument#--default=}" ;;
        *) addArgument "$argument" ;;
    esac
done
if [ "$composer" = false ] && [ "$nodejs" = false ]; then
    for argument in ${defaults:-composer nodejs}; do
        addArgument "$argument"
    done
fi

# Colours only for a terminal or a GitHub Actions log; FORCE_COLOR turns them on (for example for the output of a DDEV
# hook), NO_COLOR off.
if [ -z "${NO_COLOR:-}" ] && { [ -t 1 ] || [ -n "${GITHUB_ACTIONS:-}" ] || [ -n "${FORCE_COLOR:-}" ]; }; then
    colours='{"heading": "\u001b[1;4;38;5;45m", "package": "\u001b[1;38;5;201m", "grey": "\u001b[38;5;244m",
        "lightGrey": "\u001b[38;5;250m", "darkGrey": "\u001b[38;5;240m", "darkBlue": "\u001b[38;5;25m",
        "blue": "\u001b[38;5;39m", "yellow": "\u001b[38;5;220m", "orange": "\u001b[38;5;208m",
        "red": "\u001b[38;5;196m", "lightGreyOnRed": "\u001b[38;5;250;48;5;160m", "pass": "\u001b[1;38;5;40m",
        "white": "\u001b[1;38;5;231m", "fail": "\u001b[1;38;5;196m", "warning": "\u001b[1;38;5;231;48;5;160m",
        "reset": "\u001b[0m"}'
else
    colours='{"heading": "", "package": "", "grey": "", "lightGrey": "", "darkGrey": "", "darkBlue": "", "blue": "",
        "yellow": "", "orange": "", "red": "", "lightGreyOnRed": "", "pass": "", "white": "", "fail": "", "warning": "",
        "reset": ""}'
fi
# A terminal wraps a long line to its first column. So for a terminal, this script wraps it and keeps the
# indentation. 0: no wrap.
width=0
if [ -t 1 ]; then
    # stty reads the terminal itself. tput reads COLUMNS first, and DDEV can pass one that does not fit.
    if size=$(stty size < /dev/tty 2>/dev/null); then
        width=${size#* }
    else
        width=$(tput cols 2>/dev/null || echo 0)
    fi
else
    # A DDEV hook has no terminal, but DDEV sets COLUMNS to the width of the terminal that shows the hook's output.
    case ${COLUMNS:-} in
        '' | *[!0-9]*) ;;
        *) width=$COLUMNS ;;
    esac
fi
# The bars of the headings and of the summary: as wide as the output; without a width, 80.
barWidth=$width
[ "$barWidth" -gt 0 ] || barWidth=80

# jq functions for the output; they need $colours and $barWidth.
paints='
    def paint($colour): "\($colours[$colour] // "")\(.)\(if $colours[$colour] then $colours.reset else "" end)";
    # The text in the middle of a bar.
    def heading: ((($barWidth - length) / 2 | floor) as $left
        | (" " * $left // "") + . + (" " * ($barWidth - $left - length) // "")) | paint("heading");
    # composer says "medium", yarn and npm say "moderate". An abandoned or deprecated package counts as a severity.
    def severityColour: {unknown: "darkBlue", low: "blue", medium: "yellow", moderate: "yellow", high: "orange",
        critical: "red", abandoned: "yellow", deprecated: "yellow"}[.];
'

# npm and npx print a notice about a new npm version on stderr: it is not part of the audit.
export npm_config_update_notifier=false

# A yarn 1 lock file needs yarn 1. Under corepack, "yarn" can be a later major without "yarn audit".
yarn1() {
    if yarn --version 2>/dev/null | grep --quiet '^1\.'; then
        yarn "$@"
    elif command -v npx > /dev/null 2>&1; then
        npx --yes yarn@1 "$@"
    else
        echo "ERROR: yarn 1 is not installed, and npx is not there to get it" >&2
        return 127
    fi
}

# Prints the audit report of one lock file as JSON. The tools write warnings and failed requests to stderr; they matter
# only when no try gives a complete report. So stderr goes to the file $toolErrors.
auditJson() {
    case $1 in
        composer) composer --working-dir="$2" audit --locked --abandoned=report --format=json 2> "$toolErrors" ;;
        yarn) (cd "$2" && yarn1 audit --json --non-interactive 2> "$toolErrors") ;;
        # In a terminal, npm draws a progress bar, also with --json.
        npm) (cd "$2" && npm audit --json --no-progress 2> "$toolErrors") ;;
    esac
}

# In a terminal, a progress line with a spinner stays only until its audit ends. A log keeps the line.
progressText=''
spinner=''
showProgress() {
    progressText=$1
    if [ ! -t 1 ]; then
        echo "$1"
        return
    fi
    clearProgress
    # The cursor would blink next to the spinner.
    printf '\033[?25l'
    (
        while :; do
            for frame in ⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏; do
                printf '\r\033[K%s %s' "$progressText" "$frame"
                sleep 0.1
            done
        done
    ) &
    spinner=$!
}
clearProgress() {
    if [ -n "$spinner" ]; then
        kill "$spinner" 2>/dev/null || true
        wait "$spinner" 2>/dev/null || true
        spinner=''
        printf '\033[?25h'
    fi
    if [ -t 1 ]; then printf '\r\033[K'; fi
}
toolErrors=$(mktemp)
# A background job ignores Ctrl-C, so the spinner must end with the script.
trap 'clearProgress; rm --force "$toolErrors"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# A chain leads from a direct dependency to the parent of a package: [] for a direct dependency, null if not known.
chains='
    # The shortest chain to the package in ".". $direct: names; $dependents: {<name>: [<names that require it>]}.
    def via($direct; $dependents):
        . as $package
        | {queue: [[$package]], seen: {($package): true}, found: null}
        | until(.found != null or .queue == [];
            .queue[0] as $up
            | .queue |= .[1:]
            | if IN($direct[]; $up[-1]) then .found = $up
              else reduce (($dependents[$up[-1]] // [])[]) as $parent (.;
                  if .seen[$parent] then . else .seen[$parent] = true | .queue += [$up + [$parent]] end) end)
        | if .found then .found | reverse | .[:-1] else null end;
    # From paths that end with the package: {<package>: <shortest chain>}.
    def shortestChains:
        map({key: .[-1], value: .[:-1]}) | group_by(.key)
        | map({key: .[0].key, value: (map(.value) | min_by(length))}) | from_entries;
'

# Audits the lock files of one ecosystem and prints its report. Usage: auditEcosystem composer|nodejs [<lock file> ...]
auditEcosystem() {
    ecosystem=$1
    shift
    jq --null-input --raw-output --argjson colours "$colours" --argjson barWidth "$barWidth" --arg text "$ecosystem" \
        "$paints"'$text | heading'
    if [ $# -eq 0 ]; then
        echo "No lock files."
        return
    fi
    allowed=$(jq --compact-output --arg ecosystem "$ecosystem" \
        '.extra.ci."allow-failure-parts"[$ecosystem] // {} | {advisories: (.advisories // []), abandoned: (.abandoned // [])}' composer.json)
    results=''
    for lockFile in "$@"; do
        directory=$(dirname "$lockFile")
        # Each report becomes {complete, advisories: [{ids, module, severity, cve, title, date, url}],
        # abandoned: [{name, replacement}], via: {<package>: [<direct dependency>, …, <parent>]}}.
        # A report that is not complete means that the audit did not run.
        deprecated='[]'
        graph='null'
        case $(basename "$lockFile") in
            composer.lock)
                tool=composer
                showProgress "composer audit in $directory"
                # composer audit names no dependency paths, so they come from the lock file and its composer.json.
                graph=$(jq --null-input --compact-output --slurpfile lock "$lockFile" \
                    --slurpfile manifest "$directory/composer.json" '{
                        direct: ($manifest[0] | [(.require // {}), (.["require-dev"] // {}) | keys[]]),
                        dependents: ([$lock[0] | (.packages // [])[], (.["packages-dev"] // [])[]
                                | .name as $parent | (.require // {}) | keys[] | {child: ., parent: $parent}]
                            | group_by(.child) | map({key: .[0].child, value: map(.parent)}) | from_entries)
                    }') || graph='null'
                normalize='input | {
                    complete: has("advisories"),
                    advisories: ([.advisories // {} | .[][]
                        | {ids: ([.advisoryId, .cve, (.link // "" | scan("GHSA(?:-[0-9a-z]{4}){3}")), .sources[]?.remoteId] | map(select(. != null))),
                           module: .packageName, severity: (.severity // "unknown"), cve, title,
                           date: (.reportedAt // "" | .[:10]), url: .link}] | unique),
                    abandoned: (.abandoned // {} | to_entries | map({name: .key, replacement: .value}))
                }
                | .via = (if $graph == null then {} else [.advisories[].module, .abandoned[].name] | unique
                    | map({key: ., value: via($graph.direct; $graph.dependents)}) | from_entries end)'
                ;;
            yarn.lock)
                tool=yarn
                showProgress "yarn audit in $directory"
                if grep --quiet '^__metadata:' "$lockFile"; then
                    clearProgress
                    echo "ERROR: $lockFile is a lock file of yarn 2 or later; this script audits yarn 1 lock files only"
                    status=1
                    continue
                fi
                if ! yarn --version 2>/dev/null | grep --quiet '^1\.' && ! command -v npx > /dev/null 2>&1; then
                    clearProgress
                    echo "ERROR: yarn 1 is not installed, and npx is not there to get it"
                    status=1
                    continue
                fi
                normalize='[inputs] | {
                    complete: any(.[]; .type == "auditSummary"),
                    advisories: ([.[] | select(.type == "auditAdvisory") | .data.advisory
                        | {ids: ([.github_advisory_id] + (.cves // []) | map(select(. != null))),
                           module: .module_name, severity, cve: (.cves[0] // null), title,
                           date: (.created // "" | .[:10]), url}] | unique),
                    abandoned: [],
                    via: ([.[] | select(.type == "auditAdvisory") | .data.resolution.path | split(">")]
                        | shortestChains)
                }'
                ;;
            package-lock.json)
                tool=npm
                showProgress "npm audit in $directory"
                if ! command -v npm > /dev/null 2>&1; then
                    clearProgress
                    echo "ERROR: npm is not installed"
                    status=1
                    continue
                fi
                deprecated=$(jq --compact-output \
                    '[.packages // {} | to_entries[] | select(.value.deprecated) | .key | sub("^.*node_modules/"; "")] | unique' \
                    "$lockFile") || deprecated='[]'
                # npm 7 and later report "vulnerabilities", npm 6 reports "advisories".
                # An entry whose "via" is a package name only repeats an advisory of that package.
                # npm 7 also reports each package that depends on a vulnerable one ("effects"), up to the direct
                # dependencies ("isDirect"). npm 6 reports the paths of each advisory.
                normalize='input | {
                    via: (if has("vulnerabilities")
                        then .vulnerabilities as $vulnerabilities
                            | {direct: [$vulnerabilities[] | select(.isDirect) | .name],
                               dependents: ($vulnerabilities | map_values(.effects // []))} as $npmGraph
                            | $vulnerabilities | keys | map({key: ., value: via($npmGraph.direct; $npmGraph.dependents)})
                            | from_entries
                        else [.advisories // {} | .[] | .findings[]?.paths[]? | split(">")] | shortestChains end),
                    complete: has("metadata"),
                    advisories: ([(.vulnerabilities // {} | .[] | .via[] | objects
                            | {ids: [.url | sub("^.*/"; "")], module: .name, severity, cve: null, title, date: "",
                               url}),
                        (.advisories // {} | .[]
                            | {ids: ([.github_advisory_id, (.url | sub("^.*/"; ""))] + (.cves // []) | map(select(. != null))
                                   | reduce .[] as $id ([]; if IN(.[]; $id) then . else . + [$id] end)),
                               module: .module_name, severity, cve: (.cves[0] // null), title,
                               date: (.created // "" | .[:10]), url})] | unique),
                    abandoned: ($deprecated | map({name: ., replacement: null}))
                }'
                ;;
        esac
        # The audit services sometimes refuse a request (for example HTTP 429). Retry before giving up.
        for wait in 10 30 60 none; do
            report=$(auditJson "$tool" "$directory") || true
            # jq fails on a broken report. Its error shows with the messages of the tool, after the last try.
            result=$(printf '%s\n' "$report" | jq --null-input --compact-output --argjson deprecated "$deprecated" \
                --argjson graph "$graph" "$chains$normalize" 2>> "$toolErrors") \
                || result='{"complete": false, "advisories": [], "abandoned": [], "via": {}}'
            if printf '%s\n' "$result" | jq --exit-status '.complete' > /dev/null; then
                break
            fi
            clearProgress
            if [ "$wait" = none ]; then
                # The messages of the last try tell why the audit stays incomplete.
                cat "$toolErrors" >&2
                break
            fi
            echo "The audit of $lockFile gave no complete report. Next try in $wait seconds."
            sleep "$wait"
            showProgress "$progressText"
        done
        clearProgress
        result=$(printf '%s\n' "$result" | jq --compact-output --arg lockFile "$lockFile" '. + {lockFile: $lockFile}')
        results="$results$result
    "
    done
    if [ -z "$results" ]; then
        return
    fi

    # One report for all lock files: an advisory or a package that several lock files have comes once. Its entry with a
    # date wins; the IDs of all its entries count for the allow list.
    merge='
        def withoutRepeats: reduce .[] as $item ([]; if IN(.[]; $item) then . else . + [$item] end);
        def merge: . as $reports | {
            lockFiles: [$reports[].lockFile],
            incomplete: [$reports[] | select(.complete | not) | .lockFile],
            advisories: ([$reports[] | .lockFile as $lockFile | .advisories[] | . + {lockFiles: [$lockFile]}]
                | group_by([.module, .ids[0]])
                | map((sort_by(.date == "") | .[0])
                    + {ids: (map(.ids[]) | withoutRepeats), lockFiles: (map(.lockFiles[]) | unique)})
                | map(.ignored = any(.ids[]; IN($allowed.advisories[])))),
            abandoned: ([$reports[] | .lockFile as $lockFile | .abandoned[] | . + {lockFiles: [$lockFile]}]
                | group_by(.name) | map(.[0] + {lockFiles: (map(.lockFiles[]) | unique)})
                | map(.ignored = (.name | IN($allowed.abandoned[])))),
            # A direct dependency in one lock file wins, else the shortest chain.
            via: ([$reports[] | .via // {} | to_entries[]] | group_by(.key)
                | map({key: .[0].key, value: (map(.value | select(. != null))
                    | if any(.[]; . == []) then [] else min_by(length) end)})
                | from_entries)
        };'
    printf '%s' "$results" | jq --slurp --raw-output --argjson allowed "$allowed" --arg ecosystem "$ecosystem" \
        --argjson colours "$colours" --argjson width "$width" --argjson barWidth "$barWidth" --arg filter "$filter" \
        "$paints$merge"'
        # Breaks the line at spaces; colour codes take no width. A word longer than the line stays whole.
        def wrap($indent):
            if $width <= 0 then . else
                reduce (split(" ")[]) as $word ({lines: [], line: null};
                    if .line == null then .line = $word
                    elif (.line + " " + $word | gsub("\u001b\\[[0-9;]*m"; "") | length) <= $width
                    then .line += " " + $word
                    elif $word == "" then .
                    else .lines += [.line] | .line = $indent + $word end)
                | (.lines + [.line])[]
            end;
        # The first column tells what needs work: "(ignored)", else the date in light grey on red. "?" stands for no
        # date: npm 7 and later report none, and an abandoned package has none.
        def first:
            if .ignored then ("(ignored)" | paint("grey")) + "  "
            else ((.date // "") | if . != "" then . else "?" end | . + " " * (10 - length) | paint("lightGreyOnRed"))
                + " " end;
        # Padded to the width of "deprecated", so the next columns line up.
        def severity: (severityColour as $colour | if $colour then paint($colour) else . end)
            + (" " * (10 - length) // "");
        merge
        | (.lockFiles | length > 1) as $several
        # The lock files of an entry, unless it is only in the one of the project root.
        | def where:
            if $several and (.lockFiles | length > 1 or (.[0] | sub("^\\./"; "") | contains("/")))
            then " " + ("[\(.lockFiles | join(", "))]" | paint("grey")) else "" end;
        (if $ecosystem == "nodejs" then "deprecated" else "abandoned" end) as $abandonedWord
        # --filter: only what is new, or only what is ignored.
        | def shown: select($filter == "" or (.ignored == ($filter == "ignored")));
        [.advisories[] | shown] as $advisories
        | [.abandoned[] | shown] as $abandoned
        | .via as $via
        | (([$advisories[].module, $abandoned[].name] | unique[]) as $package
            # The package is padded to 25, so the chains start in one column.
            | ($package | paint("package"))
                + ($via[$package] // [] | if . == [] then "" else
                    (" " * (25 - ($package | length)) // "") + " " + ("via" | paint("lightGrey")) + " "
                        + (map(paint("lightGrey")) | join(" \("›" | paint("darkGrey")) ")) end)
                | wrap("    "),
                ($abandoned[] | select(.name == $package)
                    | "  \(first)\($abandonedWord | severity)\(if .replacement then " use \(.replacement)" else "" end)"
                        + where
                    | sub(" +$"; "") | wrap("    ")),
                ($advisories | map(select(.module == $package)) | sort_by(.date, .ids[0]) | .[]
                    # The URL names the advisory, so the line shows no other ID.
                    | ("  \(first)\(.severity | severity)\(if .cve != null then " \(.cve)" else "" end)"
                        + "\(if .url then " \(.url)" else "" end)\(where)"
                        | wrap("    ")),
                    ("    \(.title | sub("\\.$"; ""))" | wrap("    ")))),
            (.incomplete[] | "ERROR: the audit of \(.) gave no complete report" | paint("fail"))
    '
    # For the summary at the end: the severities of what is not ignored and of what is, and the number of incomplete
    # audits.
    findings="$findings$(printf '%s' "$results" | jq --slurp --compact-output --argjson allowed "$allowed" \
        --arg ecosystem "$ecosystem" "$merge"'
        merge
        | ([.advisories[] | {ignored, severity}]
            + [.abandoned[] | {ignored, severity: (if $ecosystem == "nodejs" then "deprecated" else "abandoned" end)}])
            as $all
        | {incomplete: (.incomplete | length),
            severities: [$all[] | select(.ignored | not) | .severity],
            ignored: [$all[] | select(.ignored) | .severity]}')
"
}

# Prints each word once, in its first order.
withoutRepeats() {
    printf '%s\n' "$@" | awk '!seen[$0]++'
}

status=0
findings=''
# shellcheck disable=SC2046,SC2086 # The paths of the lock files contain no spaces.
if [ "$composer" = true ]; then
    auditEcosystem composer $(withoutRepeats $composerLocks)
fi
# shellcheck disable=SC2046,SC2086
if [ "$nodejs" = true ]; then
    [ "$composer" = false ] || echo
    auditEcosystem nodejs $(withoutRepeats $nodejsLocks)
fi

# The directories with a yarn.lock and a package-lock.json: yarn and npm can install different versions there.
# shellcheck disable=SC2046,SC2086
bothLocks=$(for lockFile in $(withoutRepeats $nodejsLocks); do
    directory=$(dirname "$lockFile")
    if [ -f "$directory/yarn.lock" ] && [ -f "$directory/package-lock.json" ]; then echo "$directory"; fi
done | jq --raw-input --slurp --compact-output 'split("\n") | map(select(. != "")) | unique')

# One summary for all ecosystems, under a bar: what is not ignored (green if nothing fails), what is ignored, and a
# warning for two lock files of Node.js in one directory.
printf '%s' "$findings" | jq --slurp --raw-output --argjson colours "$colours" --argjson barWidth "$barWidth" \
    --argjson errors "$status" --argjson bothLocks "$bothLocks" "$paints"'
    # "<number> <text> (<number>× <severity>, …)": the text in $colour, the brackets in $brackets, the severities in
    # theirs, the rest in $rest ("none": no colour).
    def count($text; $colour; $brackets; $rest):
        ["unknown", "low", "medium", "moderate", "high", "critical", "abandoned", "deprecated"] as $order
        | . as $severities
        | ("\(length) \($text)" | paint($colour))
            + (if $severities == [] then "" else " " + ("(" | paint($brackets))
                + ([($order + ($severities - $order | unique))[] as $severity
                    | ($severities | map(select(. == $severity)) | length) as $number
                    | select($number > 0)
                    | ($severity | severityColour) as $severityColour
                    | ("\($number)× " | paint($rest))
                        + ($severity | paint($severityColour // $rest))]
                | join(", " | paint($rest))) + (")" | paint($brackets)) end);
    [.[].severities[]] as $severities
    | ([.[].incomplete] | add // 0) as $incomplete
    | "",
        ("summary" | heading),
        "",
        ([.[].ignored[]] | count("ignored advisories"; "lightGrey"; "lightGrey"; "lightGrey")),
        ($severities | count("new advisories";
                if $severities == [] and $incomplete == 0 and $errors == 0 then "pass" else "white" end;
                "lightGrey"; "none"))
            + (if $incomplete == 0 then "" else ", " + ("\($incomplete) incomplete audits" | paint("fail")) end),
        ($bothLocks[] | " WARNING: yarn.lock and package-lock.json in \(.) " | paint("warning")),
        # The end of the box: the line of the heading, without a name.
        (" " * $barWidth | paint("heading"))'
if printf '%s' "$findings" | jq --slurp --exit-status 'any(.[]; .severities != [] or .incomplete > 0)' > /dev/null; then
    status=1
fi
exit $status
