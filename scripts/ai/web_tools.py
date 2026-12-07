#!/usr/bin/env python3
"""Web tools for the AI sidebar's search toggle, for models without built-in search.

    web_tools.py search QUERY   Top results from SearXNG (title, URL, snippet)
    web_tools.py fetch URL      A page's readable text

Environment: SEARXNG_URL (a SearXNG instance with the json format enabled), WEB_MAX_RESULTS,
WEB_MAX_CHARS. Standard library only. fetch refuses local and private addresses (also after a
redirect), so a page or prompt can't make the model probe the local network.
"""

import html.parser
import ipaddress
import json
import os
import re
import socket
import sys
import urllib.error
import urllib.parse
import urllib.request

USER_AGENT = "Mozilla/5.0 (X11; Linux x86_64; rv:140.0) Gecko/20100101 Firefox/140.0"
TIMEOUT = 15
MAX_DOWNLOAD = 3 * 1024 * 1024


def fail(message):
    print(message, file=sys.stderr)
    sys.exit(1)


def env_int(name, default):
    try:
        return max(1, int(os.environ.get(name, default)))
    except ValueError:
        return default


# ---------------------------------------------------------------- search
def search(query):
    base = os.environ.get("SEARXNG_URL", "").strip().rstrip("/")
    if not base:
        fail("No SearXNG address is set (ai.webSearch.searxngUrl)")
    url = f"{base}/search?" + urllib.parse.urlencode({"q": query, "format": "json"})
    request = urllib.request.Request(url, headers={"User-Agent": USER_AGENT, "Accept": "application/json"})
    try:
        with urllib.request.urlopen(request, timeout=TIMEOUT) as response:
            data = json.load(response)
    except urllib.error.HTTPError as error:
        hint = " (is the json format enabled in SearXNG's settings.yml?)" if error.code == 403 else ""
        fail(f"SearXNG answered HTTP {error.code}{hint}")
    except (urllib.error.URLError, OSError) as error:
        fail(f"Can't reach SearXNG at {base}: {getattr(error, 'reason', error)}")
    except json.JSONDecodeError:
        fail("SearXNG didn't return JSON (is the json format enabled in its settings.yml?)")

    lines = []
    for answer in data.get("answers", [])[:2]:
        text = answer.get("answer") if isinstance(answer, dict) else str(answer)
        if text:
            lines.append(f"Answer: {text}\n")
    for infobox in data.get("infoboxes", [])[:1]:
        content = (infobox.get("content") or "").strip()
        if content:
            lines.append(f"{infobox.get('infobox', 'Info')}: {content[:600]}\n")

    # Some engines return relative redirect links ("http:///go/..."): useless to the model, so skip them
    results = [result for result in data.get("results", []) if urllib.parse.urlparse(result.get("url") or "").hostname]
    results = results[: env_int("WEB_MAX_RESULTS", 6)]
    for number, result in enumerate(results, 1):
        title = (result.get("title") or "").strip()
        snippet = re.sub(r"\s+", " ", result.get("content") or "").strip()
        lines.append(f"{number}. {title}\n   {result.get('url', '')}")
        if snippet:
            lines.append(f"   {snippet[:400]}")
        if result.get("publishedDate"):
            lines.append(f"   Published: {result['publishedDate']}")
        lines.append("")
    if not results and not lines:
        unresponsive = [engine[0] for engine in data.get("unresponsive_engines", []) if engine]
        note = f" (engines that failed: {', '.join(unresponsive)})" if unresponsive else ""
        print(f"No results for: {query}{note}")
        return
    print("\n".join(lines).strip())


# ---------------------------------------------------------------- fetch
def check_public(host):
    try:
        addresses = {info[4][0] for info in socket.getaddrinfo(host, None)}
    except socket.gaierror:
        fail(f"Can't resolve {host}")
    for address in addresses:
        ip = ipaddress.ip_address(address.split("%")[0])
        if not ip.is_global:
            fail(f"Refusing to fetch {host}: it's a local or private address ({ip})")


class PublicOnlyRedirects(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, request, fp, code, message, headers, new_url):
        parsed = urllib.parse.urlparse(new_url)
        if parsed.scheme not in ("http", "https") or not parsed.hostname:
            fail(f"Refusing a redirect to {new_url}")
        check_public(parsed.hostname)
        return super().redirect_request(request, fp, code, message, headers, new_url)


class TextExtractor(html.parser.HTMLParser):
    SKIP = {"script", "style", "noscript", "svg", "template", "iframe", "head", "nav", "footer", "form"}
    BLOCKS = {"p", "div", "section", "article", "main", "header", "li", "ul", "ol", "table", "tr", "br",
              "h1", "h2", "h3", "h4", "h5", "h6", "pre", "blockquote", "dd", "dt", "figcaption"}

    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.parts = []
        self.skipping = 0
        self.title = ""
        self.in_title = False
        self.title_done = False  # Only the first <title>: inline SVGs have their own

    def handle_starttag(self, tag, attrs):
        if tag == "title" and not self.title_done:
            self.in_title = True
        elif tag in self.SKIP:
            self.skipping += 1
        elif tag in self.BLOCKS:
            self.parts.append("\n")
            if tag == "li":
                self.parts.append("- ")
            elif tag in ("h1", "h2", "h3"):
                self.parts.append("## ")

    def handle_endtag(self, tag):
        if tag == "title" and self.in_title:
            self.in_title = False
            self.title_done = True
        elif tag in self.SKIP:
            self.skipping = max(0, self.skipping - 1)
        elif tag in self.BLOCKS:
            self.parts.append("\n")

    def handle_data(self, data):
        if self.in_title:
            self.title += data
        elif not self.skipping:
            self.parts.append(data)

    def text(self):
        text = "".join(self.parts)
        text = re.sub(r"[ \t\r\f\v]+", " ", text)
        text = re.sub(r" *\n *", "\n", text)
        return re.sub(r"\n{3,}", "\n\n", text).strip()


def fetch(url):
    if not re.match(r"^https?://", url, re.IGNORECASE):
        url = "https://" + url
    parsed = urllib.parse.urlparse(url)
    if not parsed.hostname:
        fail(f"Not a URL: {url}")
    check_public(parsed.hostname)

    opener = urllib.request.build_opener(PublicOnlyRedirects)
    request = urllib.request.Request(url, headers={
        "User-Agent": USER_AGENT,
        "Accept": "text/html,application/xhtml+xml,text/plain;q=0.9,*/*;q=0.5",
    })
    try:
        with opener.open(request, timeout=TIMEOUT) as response:
            final_url = response.geturl()
            content_type = response.headers.get_content_type()
            charset = response.headers.get_content_charset() or "utf-8"
            body = response.read(MAX_DOWNLOAD)
    except urllib.error.HTTPError as error:
        fail(f"HTTP {error.code} from {url}")
    except (urllib.error.URLError, OSError) as error:
        fail(f"Can't fetch {url}: {getattr(error, 'reason', error)}")

    raw = body.decode(charset, errors="replace")
    title = ""
    if content_type in ("text/html", "application/xhtml+xml"):
        extractor = TextExtractor()
        extractor.feed(raw)
        text = extractor.text()
        title = re.sub(r"\s+", " ", extractor.title).strip()
    elif content_type.startswith("text/") or content_type in ("application/json", "application/xml"):
        text = raw.strip()
    else:
        fail(f"Can't read {content_type} content")

    max_chars = env_int("WEB_MAX_CHARS", 12000)
    if len(text) > max_chars:
        text = text[:max_chars].rsplit("\n", 1)[0] + f"\n\n[... cut off: {len(text) - max_chars} more characters]"
    header = f"Title: {title}\nURL: {final_url}" if title else f"URL: {final_url}"
    print(f"{header}\n\n{text or '(no readable text)'}")


if __name__ == "__main__":
    if len(sys.argv) != 3 or sys.argv[1] not in ("search", "fetch"):
        fail("Usage: web_tools.py search QUERY | fetch URL")
    if sys.argv[1] == "search":
        search(sys.argv[2])
    else:
        fetch(sys.argv[2])
