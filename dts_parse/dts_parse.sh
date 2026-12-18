#!/bin/sh
# dts_parse.sh - include order, label resolution, override tracing and #if guards
#
# Usage:
#   dts_parse.sh FILE.dts             summary per file: + new node, ~ override/reopen
#                                     [Cn] = node exists only when condition Cn is true
#   dts_parse.sh FILE.dts -a          every label -> full node path (file:line, guard)
#   dts_parse.sh FILE.dts -l LABEL    where LABEL is defined, who overrides it and under
#                                     which #if, the final property values, and the macros
#
# Notes:
#   - Only #include "file" found next to the including file is followed.
#   - #if is NOT evaluated. Nodes in every branch are listed, each tagged with its guard.
#   - Macros are looked up only in the parsed .dts/.dtsi (#define / #undef lines).
#     Macros from <headers>, -D or the build system are reported as "not defined".
#   - Only node guards are tracked, not guards around single properties.
#   - Labels are resolved after ALL files are read (same as dtc does).

usage() { echo "Usage: $0 FILE.dts [-a | -l LABEL]" >&2; exit 1; }

[ "$#" -ge 1 ] || usage
dts_file=$1
shift
mode=sum
label=
case "$1" in
    "")  ;;
    -a)  mode=all ;;
    -l)  [ -n "$2" ] || usage; mode=label; label=$2 ;;
    *)   usage ;;
esac

case "$dts_file" in
    *.dts) ;;
    *) echo "Please provide a valid .dts file path" >&2; exit 1 ;;
esac
[ -f "$dts_file" ] || { echo "Please provide a valid .dts file path" >&2; exit 1; }

TMP=$(mktemp -d) || exit 1
trap 'rm -rf "$TMP"' EXIT INT TERM
: > "$TMP/order"
: > "$TMP/tree"

find_includes() {
    dir=$(dirname "$1")
    awk '
        match($0, /#include[ \t]+"[^"]+"/) {
            s = substr($0, RSTART, RLENGTH)
            sub(/^[^"]*"/, "", s); sub(/"$/, "", s)
            print s
        }
    ' "$1" | while IFS= read -r inc; do
        [ -e "$dir/$inc" ] && printf '%s\n' "$inc"
    done
}

walk() {
    local file indent dir includes inc pad
    file=$1; indent=$2
    dir=$(dirname "$file")
    includes=$(find_includes "$file")
    if [ "$indent" -ge 2 ]; then
        pad=$((indent - 2))
        printf '%*s└─' "$pad" "" >> "$TMP/tree"
    fi
    basename "$file" >> "$TMP/tree"
    for inc in $includes; do
        walk "$dir/$inc" $((indent + 2))
    done
    echo "$file" >> "$TMP/order"      # children first = parse order
}

walk "$dts_file" 0

cat > "$TMP/p.awk" <<'AWK'
function trim(s) { sub(/^[ \t\r]+/, "", s); sub(/[ \t\r]+$/, "", s); return s }
function sh(f) { sub(/.*\//, "", f); return f }

# ---------- preprocessor: #if stack and #define table ----------
function dir_clean(s) {
    sub(/\\[ \t\r]*$/, "", s)
    sub(/\/\*.*\*\//, " ", s)
    sub(/\/\/.*$/, "", s)
    return s
}
function is_simple(s) { return (s ~ /^!?(defined\()?[A-Za-z_][A-Za-z0-9_]*\)?$/) }
function neg_text(s) {
    if (s ~ /^!defined\([A-Za-z0-9_]+\)$/) return substr(s, 2)
    if (is_simple(s)) return "!" s
    return "!(" s ")"
}
function negate_cur() {
    if (cn > 0 && cur[cn] != "") { nneg[cn]++; neg[cn, nneg[cn]] = cur[cn] }
}
function cond_now(   i, k, ne, el, safe, t) {
    ne = 0
    for (i = 1; i <= cn; i++) {
        for (k = 1; k <= nneg[i]; k++) { el[++ne] = neg_text(neg[i, k]); safe[ne] = 1 }
        if (cur[i] != "") { el[++ne] = cur[i]; safe[ne] = 0 }
    }
    if (ne == 0) return ""
    if (ne == 1) return el[1]
    t = ""
    for (k = 1; k <= ne; k++)
        t = t (t == "" ? "" : " && ") ((safe[k] || is_simple(el[k])) ? el[k] : "(" el[k] ")")
    return t
}
function do_directive(s,   kw, arg, name, rest) {
    s = trim(s); sub(/^#[ \t]*/, "", s)
    if (!match(s, /^[a-z]+/)) return
    kw = substr(s, 1, RLENGTH); arg = trim(substr(s, RLENGTH + 1))
    if (kw == "if")          { cn++; cur[cn] = arg; nneg[cn] = 0 }
    else if (kw == "ifdef")  { cn++; cur[cn] = "defined(" arg ")"; nneg[cn] = 0 }
    else if (kw == "ifndef") { cn++; cur[cn] = "!defined(" arg ")"; nneg[cn] = 0 }
    else if (kw == "elif")   { negate_cur(); if (cn > 0) cur[cn] = arg }
    else if (kw == "else")   { negate_cur(); if (cn > 0) cur[cn] = "" }
    else if (kw == "endif")  { if (cn > 0) cn-- }
    else if (kw == "define" || kw == "undef") {
        if (!match(arg, /^[A-Za-z_][A-Za-z0-9_]*/)) return
        name = substr(arg, 1, RLENGTH); rest = trim(substr(arg, RLENGTH + 1))
        ndef[name]++
        if (kw == "undef") dv[name, ndef[name]] = "#undef  (" sh(dirfile) ":" dirline ")"
        else dv[name, ndef[name]] = "= " (rest == "" ? "(defined, no value)" : rest) "  (" sh(dirfile) ":" dirline ")"
    }
}
function cid(t) { if (!(t in cidx)) { cidx[t] = ++ncond; ctxt[ncond] = t } return "C" cidx[t] }
function print_macros(t, pad,   tok, k, seenm) {
    delete seenm
    while (match(t, /[A-Za-z0-9_]+/)) {
        tok = substr(t, RSTART, RLENGTH); t = substr(t, RSTART + RLENGTH)
        if (tok ~ /^[0-9]/ || tok == "defined" || (tok in seenm)) continue
        seenm[tok] = 1
        if (ndef[tok] > 0) { for (k = 1; k <= ndef[tok]; k++) printf "%s%s %s\n", pad, tok, dv[tok, k] }
        else printf "%s%s : not defined in the parsed .dts/.dtsi (header, -D or build system)\n", pad, tok
    }
}

# ---------- node tree ----------
function add_prop(s,   id) {
    gsub(/[ \t\r]+/, " ", s); s = trim(s)
    if (s == "" || depth < 1) return
    id = idst[depth]; bnp[id]++; bprop[id, bnp[id]] = s
}
function flush_complete(   p, s) {
    while ((p = index(stmt, ";")) > 0) {
        s = substr(stmt, 1, p - 1); stmt = substr(stmt, p + 1)
        add_prop(s)
    }
}
function open_block(h,   name, labs, l, id, par, path, la, n, i) {
    name = h; labs = ""
    while (match(name, /^[A-Za-z_][A-Za-z0-9_]*[ \t]*:[ \t]*/)) {
        l = substr(name, 1, RLENGTH); sub(/[ \t]*:[ \t]*$/, "", l)
        labs = labs (labs == "" ? "" : ",") l
        name = substr(name, RLENGTH + 1)
    }
    name = trim(name)
    depth++
    id = ++nb
    bfile[id] = FILENAME; bline[id] = FNR; bname[id] = name
    blabels[id] = labs; bdepth[id] = depth
    bcond[id] = cond_now()
    par = (depth > 1) ? idst[depth - 1] : 0
    bparent[id] = par
    if (depth == 1)            path = name
    else if (bpath[par] == "/") path = "/" name
    else                        path = bpath[par] "/" name
    # &{/path} { ... }  (converted to "&@/path" before parsing)
    if (depth == 1 && name ~ /^&@\//) { path = substr(name, 3); bname[id] = "&{" path "}" }
    bpath[id] = path
    idst[depth] = id
    if (labs != "") {
        n = split(labs, la, ",")
        for (i = 1; i <= n; i++) if (!(la[i] in labelblk)) labelblk[la[i]] = id
    }
}
# Resolve "&label/child" to the real path of the node that label names
function rpath(id,   p, i, ref, rest, b) {
    if (id in rp) return rp[id]
    p = bpath[id]
    if (substr(p, 1, 1) == "&") {
        i = index(p, "/")
        if (i) { ref = substr(p, 2, i - 2); rest = substr(p, i) }
        else   { ref = substr(p, 2);        rest = "" }
        if ((ref in labelblk) && labelblk[ref] != id && !(labelblk[ref] in busy)) {
            busy[id] = 1
            b = rpath(labelblk[ref])
            delete busy[id]
            p = b rest
        }
    }
    rp[id] = p
    return p
}
# guard tag, shown only when it differs from the parent node's guard
function tag_of(id) {
    if (bcond[id] != "" && bcond[id] != bcond[bparent[id]]) return " [" cid(bcond[id]) "]"
    return ""
}

FNR == 1 { nf++; ford[nf] = FILENAME; fstart[nf] = nb + 1; depth = 0; incom = 0; stmt = ""; cont = 0; cn = 0 }

# 2nd, 3rd... line of a directive that ends with "\"
cont { dirbuf = dirbuf " " dir_clean($0); cont = ($0 ~ /\\[ \t\r]*$/); if (!cont) do_directive(dirbuf); next }
# preprocessor directive (also #error / #warning / #pragma)
/^[ \t]*#[ \t]*(include|define|undef|ifdef|ifndef|if|else|elif|endif|error|warning|pragma)([ \t"<(]|$)/ {
    dirbuf = dir_clean($0); dirfile = FILENAME; dirline = FNR
    cont = ($0 ~ /\\[ \t\r]*$/); if (!cont) do_directive(dirbuf)
    next
}

{
    # 1) strip comments (also multi-line)
    line = $0; out = ""
    while (line != "") {
        if (incom) {
            p = index(line, "*/")
            if (!p) { line = ""; break }
            line = substr(line, p + 2); incom = 0
        } else {
            p = index(line, "/*"); q = index(line, "//")
            if (q && (!p || q < p)) { out = out substr(line, 1, q - 1); line = ""; break }
            if (!p) { out = out line; line = ""; break }
            out = out substr(line, 1, p - 1) " "
            line = substr(line, p + 2); incom = 1
        }
    }
    # 1b) &{/path} -> &@/path, so its braces do not confuse the brace walker
    while (match(out, /&\{[^}]*\}/))
        out = substr(out, 1, RSTART - 1) "&@" substr(out, RSTART + 2, RLENGTH - 3) substr(out, RSTART + RLENGTH)
    # 2) walk the braces
    rest = out
    while (match(rest, /[{}]/)) {
        ch = substr(rest, RSTART, 1)
        stmt = stmt " " substr(rest, 1, RSTART - 1)
        rest = substr(rest, RSTART + 1)
        flush_complete()
        if (ch == "{") { open_block(trim(stmt)); stmt = "" }
        else           { stmt = ""; if (depth > 0) depth-- }
    }
    stmt = stmt " " rest
    flush_complete()
}

END {
    fstart[nf + 1] = nb + 1
    for (id = 1; id <= nb; id++) rpath(id)

    if (mode == "all") {
        for (id = 1; id <= nb; id++) {
            if (blabels[id] == "") continue
            n = split(blabels[id], la, ",")
            for (i = 1; i <= n; i++) {
                printf "%-26s %s   (%s:%d)", la[i], rp[id], sh(bfile[id]), bline[id]
                if (bcond[id] != "") printf "   if: %s", bcond[id]
                printf "\n"
            }
        }
        exit
    }

    if (mode == "label") {
        if (!(want in labelblk)) { print "Label '" want "' is not defined in any parsed file."; exit }
        d = labelblk[want]; target = rp[d]
        printf "%s -> %s\n\n", want, target
        alltxt = ""
        for (id = 1; id <= nb; id++) {
            if (rp[id] != target) continue
            if (id == d)                         kind = "definition"
            else if (bdepth[id] == 1)            kind = "override via " bname[id]
            else                                 kind = "reopened"
            printf "%s:%d  [%s]", sh(bfile[id]), bline[id], kind
            if (bcond[id] != "") { printf "   only if: %s", bcond[id]; alltxt = alltxt " " bcond[id] }
            else printf "   (always)"
            printf "\n"
            for (k = 1; k <= bnp[id] + 0; k++) {
                s = bprop[id, k]
                printf "    %s;\n", s
                if (s ~ /^\/delete-property\//) { nm = trim(substr(s, 18)); eff[nm] = ""; if (!(nm in pos)) { pos[nm] = ++np; pname[np] = nm } continue }
                nm = s; i = index(s, "="); if (i) nm = trim(substr(s, 1, i - 1))
                if (!(nm in pos)) { pos[nm] = ++np; pname[np] = nm }
                eff[nm] = s
            }
        }
        print "\nFinal values (last one wins, if all guards above are true):"
        for (k = 1; k <= np; k++) if (eff[pname[k]] != "") printf "    %s;\n", eff[pname[k]]
        if (trim(alltxt) != "") { print "\nMacros used in the guards above:"; print_macros(alltxt, "    ") }
        exit
    }

    # summary
    for (f = 1; f <= nf; f++) {
        print sh(ford[f])
        for (id = fstart[f]; id < fstart[f + 1]; id++) {
            p = rp[id]
            if (bdepth[id] == 1 && bname[id] == "/") { seen[p] = 1; continue }
            if (bdepth[id] == 1) {
                printf "  ~ %-36s %d props%s\n", bname[id], bnp[id] + 0, tag_of(id)
            } else if (p in seen) {
                printf "  ~ %-36s reopened, %d props%s\n", bname[id], bnp[id] + 0, tag_of(id)
            } else {
                ind = (bdepth[id] > 2) ? sprintf("%*s", (bdepth[id] - 2) * 2, "") : ""
                lb  = (blabels[id] != "") ? " (" blabels[id] ")" : ""
                printf "  %s+ %s%s   under %s%s\n", ind, bname[id], lb, bpath[bparent[id]], tag_of(id)
            }
            # an override (&label) is not a definition, so it must not mark the node as seen
            if (bdepth[id] != 1) seen[p] = 1
        }
    }
    if (ncond > 0) {
        print "\nConditions  ([Cn] above = node exists only when Cn is true; #if is not evaluated)"
        print "-----------------------------------------------------------------------------"
        for (c = 1; c <= ncond; c++) {
            print "  C" c ": " ctxt[c]
            print_macros(ctxt[c], "        ")
        }
    }
}
AWK

files=$(cat "$TMP/order")
case "$mode" in
    sum)
        echo "Include order"; echo "-------------"
        cat "$TMP/tree"
        echo
        echo "Parse order  (+ new node, ~ override/reopen)"
        echo "--------------------------------------------"
        ;;
esac
# shellcheck disable=SC2086
awk -v mode="$mode" -v want="$label" -f "$TMP/p.awk" $files
