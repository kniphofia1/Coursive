package portable

import (
	"fmt"
	"regexp"
	"strings"
)

var (
	closeFence   = regexp.MustCompile("^ {0,3}(`{3,}|~{3,})[ \t]*\\r?\\n?$")
	openFence    = regexp.MustCompile("^ {0,3}(`{3,}|~{3,})(.*)$")
	uiTag        = regexp.MustCompile(`^ui:([^\s\p{Z}\v\x{FEFF}]+)`)
	uiTitle      = regexp.MustCompile(`(?:[\s\p{Z}\v\x{FEFF}]|^)title[\s\p{Z}\v\x{FEFF}]*=[\s\p{Z}\v\x{FEFF}]*"([^"]*)"`)
	uiField      = regexp.MustCompile(`^([a-zA-Z_]\w*(?:[\s\p{Z}\v\x{FEFF}]+\w+)?)[\s\p{Z}\v\x{FEFF}]*[:：][\s\p{Z}\v\x{FEFF}]*(.*)$`)
	uiCompactRef = regexp.MustCompile(`^kind[\s\p{Z}\v\x{FEFF}]*[:：][\s\p{Z}\v\x{FEFF}]*(\w+)[\s\p{Z}\v\x{FEFF}]+id[\s\p{Z}\v\x{FEFF}]*[:：][\s\p{Z}\v\x{FEFF}]*([^\s\p{Z}\v\x{FEFF}]+)$`)
	uiItem       = regexp.MustCompile(`^(?:[-*]|\d+[.)])[\s\p{Z}\v\x{FEFF}]+`)
	uiMarker     = regexp.MustCompile(`\[\[(?:e|next):[^\]\n]*\]\]`)
	uiUnsafe     = regexp.MustCompile(`(?i)!?\[([^\]\n]*)\]\([\s\p{Z}\v\x{FEFF}]*(?:javascript|data|vbscript):[^)\n]*\)`)
	uiEdge       = regexp.MustCompile(`^([\w-]+)(?:\[(.*?)\])?[\s\p{Z}\v\x{FEFF}]*->[\s\p{Z}\v\x{FEFF}]*([\w-]+)(?:\[(.*?)\])?[\s\p{Z}\v\x{FEFF}]*(?:[:：][\s\p{Z}\v\x{FEFF}]*(.*))?$`)
	simpleLabel  = regexp.MustCompile(`^[\p{L}\p{N} _.-]+$`)
)

type teachingBlock struct {
	Kind             string
	Closed, Fallback bool
	Fields           [][2]string
}

// mapTeaching keeps ordinary code opaque, including shorter example fences
// and the original CRLF bytes. The body excludes its closing line break.
func mapTeaching(md string, prose func(string) string, convert func(teachingBlock, string) string, preview bool) string {
	var out strings.Builder
	lines := strings.SplitAfter(md, "\n")
	at, count := 0, 0
	for i := 0; i < len(lines); i++ {
		open := openFence.FindStringSubmatch(strings.TrimRight(lines[i], "\r\n"))
		if open == nil || (open[1][0] == '`' && strings.Contains(open[2], "`")) {
			continue
		}
		out.WriteString(prose(strings.Join(lines[at:i], "")))
		start := i
		fence, header := open[1], strings.TrimSpace(open[2])
		for i++; i < len(lines); i++ {
			if match := closeFence.FindStringSubmatch(lines[i]); match != nil && strings.HasPrefix(match[1], fence) {
				break
			}
		}
		closed := i < len(lines)
		at = min(i+1, len(lines))
		tag := uiTag.FindStringSubmatch(header)
		if tag == nil {
			out.WriteString(strings.Join(lines[start:at], ""))
			continue
		}
		body := strings.Join(lines[start+1:i], "")
		if closed {
			body = strings.TrimSuffix(strings.TrimSuffix(body, "\n"), "\r")
		}
		count++
		block := parseTeaching(tag[1], header, body, count, closed, preview)
		out.WriteString(convert(block, body))
		if closed && strings.HasSuffix(lines[i], "\n") {
			if strings.HasSuffix(lines[i], "\r\n") {
				out.WriteByte('\r')
			}
			out.WriteByte('\n')
		}
	}
	out.WriteString(prose(strings.Join(lines[at:], "")))
	return out.String()
}

func parseTeaching(kind, header, body string, count int, closed, preview bool) teachingBlock {
	b := teachingBlock{Kind: kind, Closed: closed, Fields: [][2]string{}}
	switch kind {
	case "steps", "formula", "plot", "check", "cards", "compare", "flow", "actions", "ref":
	default:
		b.Fallback = true
	}
	n := strings.Count(body, "\n")
	if closed || !strings.HasSuffix(body, "\n") {
		n++
	}
	if b.Fallback || count > 4 || len(header) > 4096 || len(body) > 4096 || n > 64 {
		b.Fallback = true
		return b
	}
	if m := uiTitle.FindStringSubmatch(header); m != nil {
		b.Fields = append(b.Fields, [2]string{"title", m[1]})
	}
	lines := strings.Split(body, "\n")
	if preview && !closed {
		lines = lines[:len(lines)-1]
	}
	for _, raw := range lines {
		line := strings.TrimSpace(raw)
		if line == "" || line == "---" {
			continue
		}
		item := uiItem.ReplaceAllString(line, "")
		if kind == "ref" {
			if ref := uiCompactRef.FindStringSubmatch(item); ref != nil {
				b.Fields = append(b.Fields, [2]string{"kind", ref[1]}, [2]string{"id", ref[2]})
				continue
			}
		}
		m := uiField.FindStringSubmatch(item)
		if m != nil && (kind == "cards" || kind == "steps" || kind == "compare") && strings.Contains(item, "|") {
			switch strings.ToLower(m[1]) {
			case "cols", "title", "verdict":
			default:
				m = nil
			}
		}
		if m != nil && (line == item || m[1] == "ask" || m[1] == "seek" || m[1] == "open_source") {
			key := strings.Join(strings.Fields(m[1]), " ")
			lower := strings.ToLower(key)
			if strings.HasPrefix(lower, "param ") {
				lower = "param " + key[6:]
			}
			b.Fields = append(b.Fields, [2]string{lower, strings.TrimSpace(m[2])})
		} else {
			b.Fields = append(b.Fields, [2]string{"", item})
		}
	}
	return b
}

func cleanTeaching(s string) string {
	return strings.TrimSpace(uiUnsafe.ReplaceAllString(uiMarker.ReplaceAllString(s, ""), "$1"))
}
func (b teachingBlock) values(key string) []string {
	var result []string
	for _, f := range b.Fields {
		if f[0] == key {
			result = append(result, cleanTeaching(f[1]))
		}
	}
	return result
}
func (b teachingBlock) value(key string) string {
	if values := b.values(key); len(values) > 0 {
		return values[0]
	}
	return ""
}

func (b teachingBlock) markdown(body string, mermaid bool) string {
	if b.Kind == "actions" {
		return ""
	}
	if b.Fallback {
		return "> " + strings.ReplaceAll(cleanTeaching(body), "\n", "\n> ")
	}
	title := b.value("title")
	if b.Kind == "ref" {
		if title == "" {
			title = strings.TrimSpace(b.value("kind") + " " + b.value("id"))
		}
		if title == "" {
			return ""
		}
		return "**" + title + "**"
	}
	var parts []string
	if title != "" {
		parts = append(parts, "### "+title)
	}
	items := b.values("")
	switch b.Kind {
	case "steps":
		var lines []string
		for i, item := range items {
			if i := teachingPipe(item); i >= 0 {
				name, text := item[:i], item[i+1:]
				item = "**" + strings.TrimSpace(name) + "**: " + strings.TrimSpace(text)
			}
			lines = append(lines, fmt.Sprintf("%d. %s", i+1, item))
		}
		if len(lines) > 0 {
			parts = append(parts, strings.Join(lines, "\n"))
		}
	case "formula", "plot":
		expr := b.values("tex")
		if len(expr) == 0 {
			expr = b.values("expr")
		}
		for _, s := range expr {
			parts = append(parts, "$$\n"+s+"\n$$")
		}
		var params []string
		for _, f := range b.Fields {
			if strings.HasPrefix(f[0], "param ") || f[0] == "x" || f[0] == "mark" {
				params = append(params, "- "+strings.TrimPrefix(f[0], "param ")+": "+cleanTeaching(f[1]))
			}
		}
		if len(params) > 0 {
			parts = append(parts, strings.Join(params, "\n"))
		}
		parts = append(parts, b.values("note")...)
		parts = append(parts, items...)
	case "check":
		parts = append(parts, b.checks()...)
	case "cards", "compare":
		header := "概念 | 说明"
		if b.Kind == "compare" {
			header = b.value("cols")
		}
		if header == "" {
			parts = append(parts, items...)
			break
		}
		columns := cells(header)
		lines := []string{tableRow(columns), "|" + strings.Repeat(" --- |", len(columns))}
		for _, item := range items {
			row := cells(item)
			for len(row) < len(columns) {
				row = append(row, "")
			}
			if len(row) > len(columns) {
				n := len(columns) - 1
				row = append(row[:n], strings.Join(row[n:], ` \| `))
			}
			lines = append(lines, tableRow(row))
		}
		parts = append(parts, strings.Join(lines, "\n"))
		if v := b.value("verdict"); v != "" {
			parts = append(parts, "> "+v)
		}
	case "flow":
		parts = append(parts, b.flow(items, mermaid))
	}
	if len(parts) == 0 {
		return cleanTeaching(body)
	}
	return strings.Join(parts, "\n\n")
}

func teachingPipe(line string) int {
	escaped := false
	for i, r := range line {
		if r == '|' && !escaped {
			return i
		}
		escaped = r == '\\' && !escaped
	}
	return -1
}

func cells(line string) []string {
	line = strings.TrimPrefix(strings.TrimSpace(line), "|")
	var result []string
	for i := teachingPipe(line); i >= 0; i = teachingPipe(line) {
		result = append(result, strings.TrimSpace(line[:i]))
		line = line[i+1:]
	}
	if len(result) == 0 || line != "" {
		result = append(result, strings.TrimSpace(line))
	}
	return result
}
func tableRow(c []string) string { return "| " + strings.Join(c, " | ") + " |" }

func checkOptions(line string) []string {
	var items []string
	escaped, math, at := false, false, 0
	for i, c := range line {
		if c == '$' && !escaped {
			math = !math
		}
		if c == '|' && !escaped && !math {
			items = append(items, strings.TrimSpace(line[at:i]))
			at = i + 1
		}
		escaped = c == '\\' && !escaped
	}
	return append(items, strings.TrimSpace(line[at:]))
}

func (b teachingBlock) checks() []string {
	var result []string
	var question, answer, why string
	var started bool
	var choices []string
	flush := func() {
		if !started {
			return
		}
		s := fmt.Sprintf("%d. %s", len(result)+1, question)
		for _, a := range choices {
			s += "\n   - " + a
		}
		if answer != "" && why != "" {
			answer += " — "
		}
		if answer != "" || why != "" {
			s += "\n\n> " + answer + why
		}
		result = append(result, s)
	}
	for _, f := range b.Fields {
		v := cleanTeaching(f[1])
		switch f[0] {
		case "q":
			flush()
			started = true
			question, answer, why, choices = v, "", "", nil
		case "a":
			for _, a := range checkOptions(f[1]) {
				if strings.HasPrefix(a, "*") {
					a = strings.TrimSpace(a[1:])
					answer = cleanTeaching(a)
				}
				choices = append(choices, cleanTeaching(a))
			}
		case "answer":
			answer = v
		case "why":
			why = v
		}
	}
	flush()
	return result
}

func (b teachingBlock) flow(items []string, mermaid bool) string {
	var lines, diagram []string
	labels := map[string]string{}
	ids := map[string]int{}
	for _, item := range items {
		if m := uiEdge.FindStringSubmatch(item); m != nil {
			for _, i := range []int{1, 3} {
				if _, ok := ids[m[i]]; !ok {
					ids[m[i]] = len(ids)
					labels[m[i]] = m[i]
				}
				if m[i+1] != "" {
					labels[m[i]] = m[i+1]
				}
			}
		}
	}
	for i, item := range items {
		if m := uiEdge.FindStringSubmatch(item); m != nil {
			a, z := labels[m[1]], labels[m[3]]
			item = a + " → " + z
			if m[5] != "" {
				item += ": " + m[5]
			}
			// Generate our own identifiers. Raw diagram directives, links and
			// formatting never enter a diagram, even when the target opts in.
			if simpleLabel.MatchString(a) && simpleLabel.MatchString(z) && (m[5] == "" || simpleLabel.MatchString(m[5])) {
				caption := ""
				if m[5] != "" {
					caption = "|" + m[5] + "|"
				}
				diagram = append(diagram, fmt.Sprintf("n%d[%s] -->%s n%d[%s]", ids[m[1]], a, caption, ids[m[3]], z))
			}
		}
		lines = append(lines, fmt.Sprintf("%d. %s", i+1, item))
	}
	if mermaid && len(diagram) > 0 && len(diagram) == len(lines) {
		dir := "TB"
		if b.value("dir") == "LR" {
			dir = "LR"
		}
		return "```mermaid\nflowchart " + dir + "\n" + strings.Join(diagram, "\n") + "\n```"
	}
	return strings.Join(lines, "\n")
}
