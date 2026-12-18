package main

import (
	"bufio"
	"fmt"
	"html/template"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"regexp"
	"strings"
	"testing"
	"time"
)

func testNotice(test *testing.T, handler http.HandlerFunc) *notice {
	test.Helper()
	server := httptest.NewServer(handler)
	test.Cleanup(server.Close)
	return &notice{base: "http://router.example", api: server.URL, user: "test", secret: "synthetic",
		client: server.Client(), page: template.Must(template.ParseFiles("notice.html"))}
}

func TestFilterEvidence(test *testing.T) {
	site := testNotice(test, func(writer http.ResponseWriter, request *http.Request) {
		user, secret, ok := request.BasicAuth()
		if !ok || user != "test" || secret != "synthetic" || request.Method != http.MethodGet {
			test.Error("expected authenticated local GET")
		}
		switch request.URL.Path {
		case "/control/filtering/check_host":
			if request.URL.Query().Get("qtype") != "A" || request.URL.Query().Get("name") != "ad.example" {
				test.Error("expected normalized hostname and IPv4 query")
			}
			io.WriteString(writer, `{"reason":"FilteredBlackList","rules":[{"filter_list_id":7,"text":"||ad.example^"},{"filter_list_id":0,"text":"<script>"},{"filter_list_id":42,"text":"another"}]}`)
		case "/control/filtering/status":
			io.WriteString(writer, `{"filters":[{"id":7,"name":"<Network>"}]}`)
		default:
			test.Error("unexpected AdGuard endpoint")
		}
	})
	response := httptest.NewRecorder()
	site.explain(response, httptest.NewRequest(http.MethodGet, "/blocked/?host=AD.Example.", nil))
	if response.Code != http.StatusOK || response.Header().Get("Cache-Control") != "no-store" {
		test.Fatal("unexpected page status or caching")
	}
	body := response.Body.String()
	for _, expected := range []string{"Blocked by AdGuard Home", "&lt;Network&gt; · ID 7", "||ad.example^", "Custom filtering rules · ID 0", "&lt;script&gt;", "List name unavailable · ID 42"} {
		if !strings.Contains(body, expected) {
			test.Errorf("missing evidence %q", expected)
		}
	}
	if strings.Contains(body, "<script>") || strings.Contains(body, site.secret) {
		test.Error("unescaped rule or private configuration in response")
	}
}

func TestNoticeThemes(test *testing.T) {
	site := testNotice(test, func(http.ResponseWriter, *http.Request) {
		test.Error("an empty notice must not contact AdGuard Home")
	})
	for _, path := range []string{"/ai-blocked/", "/blocked/"} {
		response := httptest.NewRecorder()
		site.explain(response, httptest.NewRequest(http.MethodGet, path, nil))
		body := response.Body.String()
		if response.Code != http.StatusOK || strings.Contains(body, "<script") || strings.Contains(body, "<link") {
			test.Fatalf("%s should render without scripts or external stylesheets", path)
		}
		if !strings.Contains(body, "prefers-color-scheme: dark") || !strings.Contains(body, "prefers-contrast: more") {
			test.Errorf("%s is missing an accessibility preference", path)
		}
		palettes := regexp.MustCompile(`:root\s*\{([^}]+)\}`).FindAllStringSubmatch(body, -1)
		colors := regexp.MustCompile(`var\((--owrt-[a-z0-9-]+)\)`).FindAllStringSubmatch(body, -1)
		if len(palettes) != 3 || len(colors) == 0 {
			test.Fatalf("%s is missing its generated gateway colors", path)
		}
		for _, palette := range palettes {
			for _, color := range colors {
				if !strings.Contains(palette[1], color[1]+":") {
					test.Errorf("missing %s in %s", color[1], path)
				}
			}
		}
	}
}

func TestLookupOutcomes(test *testing.T) {
	for _, scenario := range []struct{ check, expected string }{
		{`{"reason":"NotFilteredNotFound"}`, "No current block"},
		{`{"reason":"FilteredBlackList","rules":[]}`, "without a matching list entry"},
		{`{"reason":"FilteredBlackList","rules":[{"filter_list_id":54,"text":"x"}]}`, "List name unavailable · ID 54"},
		{`{}`, "Lookup unavailable"},
		{`bad response`, "Lookup unavailable"},
	} {
		site := testNotice(test, func(writer http.ResponseWriter, request *http.Request) {
			if request.URL.Path == "/control/filtering/status" {
				writer.WriteHeader(http.StatusServiceUnavailable)
				return
			}
			io.WriteString(writer, scenario.check)
		})
		response := httptest.NewRecorder()
		site.explain(response, httptest.NewRequest(http.MethodGet, "/blocked/?host=ad.example", nil))
		if !strings.Contains(response.Body.String(), scenario.expected) {
			test.Errorf("expected %q", scenario.expected)
		}
	}
}

func TestPageScope(test *testing.T) {
	site := testNotice(test, func(http.ResponseWriter, *http.Request) { test.Error("unexpected lookup") })
	for _, scenario := range []struct {
		method, path string
		status       int
	}{
		{http.MethodGet, "/blocked/", http.StatusOK},
		{http.MethodGet, "/ai-blocked/?host=ai.example", http.StatusOK},
		{http.MethodGet, "/other/", http.StatusNotFound},
		{http.MethodPost, "/blocked/", http.StatusMethodNotAllowed},
		{http.MethodGet, "/blocked/?host=127.0.0.1", http.StatusBadRequest},
		{http.MethodGet, "/blocked/?host=localhost", http.StatusBadRequest},
		{http.MethodGet, "/blocked/?host=https%3A%2F%2Fai.example", http.StatusBadRequest},
		{http.MethodGet, "/blocked/?host=invalid..example", http.StatusBadRequest},
		{http.MethodGet, "/blocked/?host=ai.example%3A443", http.StatusBadRequest},
	} {
		response := httptest.NewRecorder()
		site.explain(response, httptest.NewRequest(scenario.method, scenario.path, nil))
		if response.Code != scenario.status {
			test.Errorf("%s returned %d", scenario.path, response.Code)
		}
	}
}

func TestAdGuardRedirect(test *testing.T) {
	site := notice{base: "http://router.example"}
	request := httptest.NewRequest(http.MethodGet, "http://Ad.Example:80/private?foo=bar", nil)
	response := httptest.NewRecorder()
	site.redirect(response, request)
	if response.Code != http.StatusSeeOther || response.Header().Get("Location") != site.base+"/blocked/?host=ad.example" {
		test.Error("expected hostname-only redirect")
	}
	for _, target := range []string{"ai.example:443", "127.0.0.1:80", "localhost:80", "[::1]:80"} {
		response := httptest.NewRecorder()
		site.redirect(response, httptest.NewRequest(http.MethodConnect, target, nil))
		if response.Code != http.StatusForbidden {
			test.Errorf("unexpected CONNECT acceptance for %s", target)
		}
	}
}

func TestAIConnectRedirect(test *testing.T) {
	site := notice{base: "http://router.example"}
	server := httptest.NewServer(http.HandlerFunc(site.redirect))
	defer server.Close()
	conn, err := net.DialTimeout("tcp", server.Listener.Addr().String(), 2*time.Second)
	if err != nil {
		test.Fatal(err)
	}
	defer conn.Close()
	if err := conn.SetDeadline(time.Now().Add(3 * time.Second)); err != nil {
		test.Fatal(err)
	}
	reader := bufio.NewReader(conn)
	fmt.Fprint(conn, "CONNECT Ai.Example:80 HTTP/1.1\r\nHost: Ai.Example:80\r\n\r\n")
	reply, err := http.ReadResponse(reader, &http.Request{Method: http.MethodConnect})
	if err != nil || reply.StatusCode != http.StatusOK {
		test.Fatalf("CONNECT handshake failed: %v", err)
	}
	fmt.Fprint(conn, "GET /private?foo=bar HTTP/1.1\r\nHost: ignored.example\r\n\r\n")
	redirect, err := http.ReadResponse(reader, &http.Request{Method: http.MethodGet})
	if err != nil {
		test.Fatal(err)
	}
	defer redirect.Body.Close()
	if redirect.StatusCode != http.StatusSeeOther || redirect.Header.Get("Location") != site.base+"/ai-blocked/?host=ai.example" {
		test.Error("expected an AI notice using only the original CONNECT hostname")
	}
}
