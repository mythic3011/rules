package main

import (
	"context"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"html/template"
	"io"
	"log"
	"net"
	"net/http"
	"net/url"
	"os"
	"regexp"
	"strings"
	"time"
)

var label = regexp.MustCompile(`^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$`)

func hostname(raw string) string {
	host := strings.ToLower(strings.TrimSuffix(raw, "."))
	if len(host) > 253 || !strings.Contains(host, ".") || net.ParseIP(host) != nil {
		return ""
	}
	for _, part := range strings.Split(host, ".") {
		if !label.MatchString(part) {
			return ""
		}
	}
	return host
}

type match struct {
	ID   int64  `json:"filter_list_id"`
	Text string `json:"text"`
	List string
}

type result struct {
	Host, Title, Detail, Reason string
	Rules                       []match
}

type notice struct {
	base, api, user, secret string
	client                  *http.Client
	page                    *template.Template
}

func (site *notice) read(ctx context.Context, endpoint string, target any) error {
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, site.api+endpoint, nil)
	if err != nil {
		return err
	}
	request.SetBasicAuth(site.user, site.secret)
	response, err := site.client.Do(request)
	if err != nil {
		return err
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK {
		return errors.New("AdGuard lookup failed")
	}
	return json.NewDecoder(io.LimitReader(response.Body, 1<<20)).Decode(target)
}

func (site *notice) lookup(ctx context.Context, host string) result {
	answer := result{Host: host, Title: "Lookup unavailable", Detail: "AdGuard Home could not check this name. Try again shortly."}
	var check struct {
		Reason string
		Rules  []match
	}
	if site.read(ctx, "/control/filtering/check_host?qtype=A&name="+url.QueryEscape(host), &check) != nil || check.Reason == "" {
		return answer
	}
	answer.Reason = check.Reason
	if !strings.HasPrefix(check.Reason, "Filtered") {
		answer.Title = "No current block for this name"
		answer.Detail = "AdGuard Home found no blocking rule for this hostname. An alias, a cached answer or an OpenClash policy may still block the connection."
		return answer
	}
	answer.Title = "Blocked by AdGuard Home"
	answer.Detail = "AdGuard Home filtered this domain on the DIRECT route. The current DNS check returned the following evidence."
	answer.Rules = check.Rules
	if len(check.Rules) == 0 {
		answer.Detail = "AdGuard Home reported a block without a matching list entry."
		return answer
	}
	var info struct {
		Filters []struct {
			ID   int64
			Name string
		}
	}
	err := site.read(ctx, "/control/filtering/status", &info)
	for index, rule := range answer.Rules {
		name := "List name unavailable"
		if rule.ID == 0 {
			name = "Custom filtering rules"
		} else if err == nil {
			for _, filter := range info.Filters {
				if filter.ID == rule.ID && filter.Name != "" {
					name = filter.Name
					break
				}
			}
		}
		answer.Rules[index].List = name
	}
	return answer
}

func (site *notice) explain(writer http.ResponseWriter, request *http.Request) {
	writer.Header().Set("Cache-Control", "no-store")
	writer.Header().Set("Content-Security-Policy", "default-src 'none'; style-src 'unsafe-inline'; form-action 'self'; base-uri 'none'; frame-ancestors 'none'")
	writer.Header().Set("Referrer-Policy", "no-referrer")
	writer.Header().Set("X-Content-Type-Options", "nosniff")
	if request.Method != http.MethodGet && request.Method != http.MethodHead {
		writer.WriteHeader(http.StatusMethodNotAllowed)
		return
	}
	raw := request.URL.Query().Get("host")
	host := hostname(raw)
	if raw != "" && host == "" {
		http.Error(writer, "Enter a DNS hostname without a scheme, port or path.", http.StatusBadRequest)
		return
	}
	var answer result
	switch request.URL.Path {
	case "/ai-blocked/":
		answer = result{Host: host, Title: "AI direct access is blocked", Reason: "OpenClash · AI selector → DIRECT",
			Detail: "This network blocks direct connections from AI service groups to protect your public IP. Select an approved proxy in the service’s OpenClash group and retry. A TCP-only proxy also blocks QUIC so your browser can retry over TCP."}
	case "/blocked/":
		answer = result{Title: "Check a blocked domain", Detail: "Enter the hostname to see which AdGuard Home list and rule currently match its IPv4 DNS query."}
		if host != "" {
			answer = site.lookup(request.Context(), host)
		}
	default:
		writer.WriteHeader(http.StatusNotFound)
		return
	}
	writer.Header().Set("Content-Type", "text/html; charset=utf-8")
	if err := site.page.Execute(writer, answer); err != nil {
		log.Print("Could not send notice")
	}
}

func (site *notice) redirect(writer http.ResponseWriter, request *http.Request) {
	if request.Method == http.MethodConnect {
		host, port, err := net.SplitHostPort(request.Host)
		if err != nil || port != "80" || hostname(host) == "" {
			writer.WriteHeader(http.StatusForbidden)
			return
		}
		conn, stream, err := http.NewResponseController(writer).Hijack()
		if err != nil {
			return
		}
		defer conn.Close()
		if conn.SetDeadline(time.Now().Add(4*time.Second)) != nil {
			return
		}
		if _, err = io.WriteString(conn, "HTTP/1.1 200 Connection Established\r\n\r\n"); err != nil {
			return
		}
		for remaining := 32768; remaining > 0; {
			line, err := stream.ReadSlice('\n')
			if err != nil {
				return
			}
			remaining -= len(line)
			if string(line) == "\r\n" {
				fmt.Fprintf(conn, "HTTP/1.1 303 See Other\r\nLocation: %s/ai-blocked/?host=%s\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\nContent-Length: 0\r\n\r\n", site.base, hostname(host))
				return
			}
		}
		return
	}
	host := request.Host
	if strings.HasSuffix(host, ":80") {
		host = strings.TrimSuffix(host, ":80")
	}
	if hostname(host) == "" {
		writer.WriteHeader(http.StatusBadRequest)
		return
	}
	writer.Header().Set("Location", site.base+"/blocked/?host="+hostname(host))
	writer.Header().Set("Cache-Control", "no-store")
	writer.Header().Set("Referrer-Policy", "no-referrer")
	writer.Header().Set("Connection", "close")
	writer.WriteHeader(http.StatusSeeOther)
}

func serve(port int, handler http.HandlerFunc) {
	if port < 1024 || port > 65535 {
		log.Fatal("Invalid local listener port")
	}
	server := &http.Server{Addr: fmt.Sprintf("127.0.0.1:%d", port), Handler: handler,
		ReadTimeout: 5 * time.Second, WriteTimeout: 6 * time.Second, IdleTimeout: 5 * time.Second, MaxHeaderBytes: 16384}
	log.Fatal(server.ListenAndServe())
}

func main() {
	base := flag.String("router", "", "LAN IPv4 address")
	api := flag.Int("api", 0, "AdGuard Home loopback port")
	page := flag.Int("page", 0, "Loopback page port")
	sink := flag.Int("sink", 0, "Loopback redirect port")
	user := flag.String("user", "", "AdGuard Home user")
	credential := flag.String("credential", "", "Private credential file")
	view := flag.String("template", "", "Page template")
	flag.Parse()
	secret, err := os.ReadFile(*credential)
	if err != nil || len(strings.TrimSpace(string(secret))) == 0 || *user == "" || net.ParseIP(*base).To4() == nil || *api < 1 || *api > 65535 {
		log.Fatal("Invalid local notice configuration")
	}
	site := notice{base: "http://" + *base, api: fmt.Sprintf("http://127.0.0.1:%d", *api), user: *user,
		secret: strings.TrimSpace(string(secret)), page: template.Must(template.ParseFiles(*view)),
		client: &http.Client{Timeout: 2 * time.Second, Transport: &http.Transport{},
			CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}}
	go serve(*page, site.explain)
	serve(*sink, site.redirect)
}
