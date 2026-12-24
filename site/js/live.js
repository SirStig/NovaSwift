/* Live data for the site, all read straight from public GitHub files:
   - releases      GitHub Releases API (news + download buttons)
   - servers.json  the public server directory (NovaSwift-Plugins)
   - catalog.json  the community plug-in catalog
   Everything is escaped before it reaches the page: these files take
   community pull requests. Every widget degrades to a plain link. */
(function () {
  "use strict";

  var RAW = "https://raw.githubusercontent.com/SirStig/NovaSwift-Plugins/";
  var SRC = {
    releases: "https://api.github.com/repos/SirStig/NovaSwift/releases?per_page=10",
    servers: RAW + "main/servers/servers.json",
    catalog: RAW + "main/catalog.json"
  };
  var REGIONS = { "na-east": "N. America East", "na-west": "N. America West", sa: "South America", eu: "Europe", af: "Africa", me: "Middle East", as: "Asia", oc: "Oceania", global: "Global" };
  var RULES = { safe: "Safe (no real PvP losses)", full: "Full stakes", custom: "Custom rules" };

  function esc(s) {
    return String(s == null ? "" : s).replace(/[&<>"']/g, function (c) {
      return { "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c];
    });
  }
  function safeURL(u) { return /^https:\/\//i.test(u || "") ? esc(u) : ""; }
  function mb(bytes) { return bytes ? (bytes / 1048576).toFixed(bytes > 104857600 ? 0 : 1) + " MB" : ""; }
  function date(s) {
    var d = new Date(s); if (isNaN(d)) return "";
    return d.toLocaleDateString(undefined, { year: "numeric", month: "short", day: "numeric" });
  }
  function ago(s) {
    var m = Math.round((Date.now() - new Date(s)) / 60000);
    if (!(m >= 0)) return "";
    if (m < 2) return "just now";
    if (m < 60) return m + " min ago";
    var h = Math.round(m / 60); if (h < 48) return h + " h ago";
    return Math.round(h / 24) + " days ago";
  }

  /* fetch JSON with a short session cache so page hops don't refetch */
  var memo = {};
  function getJSON(key) {
    if (memo[key]) return memo[key];
    var ck = "nova:" + key, hit = null;
    try { hit = JSON.parse(sessionStorage.getItem(ck) || "null"); } catch (e) {}
    if (hit && Date.now() - hit.t < 2 * 60000) {
      // A remembered miss isn't refetched on every page.
      return (memo[key] = hit.miss ? Promise.reject(new Error(key + " missing")) : Promise.resolve(hit.v));
    }
    memo[key] = fetch(SRC[key]).then(function (r) {
      if (!r.ok) {
        if (r.status === 404) try { sessionStorage.setItem(ck, JSON.stringify({ t: Date.now(), miss: true })); } catch (e) {}
        throw new Error(key + " " + r.status);
      }
      return r.json();
    }).then(function (v) {
      try { sessionStorage.setItem(ck, JSON.stringify({ t: Date.now(), v: v })); } catch (e) {}
      return v;
    });
    return memo[key];
  }

  function pickAsset(release, kind) {
    var tests = {
      linux: /linux.*\.(tar\.gz|tgz|zip|AppImage)$/i,
      windows: /windows.*\.(zip|exe|msi)$/i,
      "macos-godot": /macos.*\.(zip|dmg)$/i,
      "server-linux": /server.*linux.*\.(tar\.gz|tgz|zip)$/i,
      "server-linux-x64": /server.*linux.*(x86_64|amd64).*\.(tar\.gz|tgz|zip)$/i,
      "server-linux-arm64": /server.*linux.*(arm64|aarch64).*\.(tar\.gz|tgz|zip)$/i,
      "server-windows": /server.*windows.*\.(zip|exe|msi)$/i,
      "server-macos": /server.*macos.*\.(zip|tar\.gz|dmg)$/i
    };
    var re = tests[kind]; if (!re) return null;
    var isServer = /^server/.test(kind);
    return (release.assets || []).filter(function (a) {
      return re.test(a.name) && (isServer || !/server/i.test(a.name));
    })[0] || null;
  }

  function wireDownloads(releases) {
    document.querySelectorAll("[data-asset]").forEach(function (el) {
      var kind = el.getAttribute("data-asset");
      for (var i = 0; i < releases.length; i++) {
        if (releases[i].draft) continue;
        var a = pickAsset(releases[i], kind);
        if (a) {
          el.href = a.browser_download_url;
          el.removeAttribute("aria-disabled");
          var label = el.querySelector("[data-label]");
          if (label && el.hasAttribute("data-ready")) label.textContent = el.getAttribute("data-ready");
          var meta = document.querySelector('[data-asset-meta="' + kind + '"]');
          if (meta) meta.textContent = releases[i].tag_name + " · " + a.name + " · " + mb(a.size);
          return;
        }
      }
    });
  }

  function renderNews(box, releases) {
    var n = parseInt(box.getAttribute("data-releases"), 10) || 3;
    var list = releases.filter(function (r) { return !r.draft; }).slice(0, n);
    if (!list.length) return;
    box.innerHTML = list.map(function (r) {
      var body = (r.body || "").replace(/\r/g, "").split("\n")
        .map(function (l) { return l.replace(/^[#>*\-\s]+/, "").replace(/[*_`]/g, "").replace(/\[([^\]]+)\]\([^)]+\)/g, "$1").trim(); })
        .filter(function (l) { return l.length > 30; })[0] || "";
      if (body.length > 220) body = body.slice(0, 217).replace(/\s+\S*$/, "") + "…";
      return '<article><time datetime="' + esc(r.published_at) + '">' + esc(date(r.published_at)) +
        (r.prerelease ? ' · <span class="badge warn">Beta</span>' : "") + "</time>" +
        "<h3>" + esc(r.name || r.tag_name) + "</h3>" +
        (body ? "<p>" + esc(body) + "</p>" : "") +
        '<a class="more" href="' + safeURL(r.html_url) + '" target="_blank" rel="noopener">Release notes →</a></article>';
    }).join("");
  }

  if (document.querySelector("[data-asset], [data-releases], [data-latest-version]")) {
    getJSON("releases").then(function (rel) {
      if (!Array.isArray(rel)) return;
      wireDownloads(rel);
      document.querySelectorAll("[data-releases]").forEach(function (b) { renderNews(b, rel); });
      document.querySelectorAll("[data-latest-version]").forEach(function (el) {
        var r = rel.filter(function (x) { return !x.draft && /^v\d/.test(x.tag_name); })[0];   // the game, not server-v…
        if (r) el.textContent = r.tag_name;
      });
    }).catch(function () {});
  }

  function loadServers() {
    // Just the directory. Live status (online, players, ping) is shown in the game's Browse tab, which
    // queries each server directly; browsers can't send that UDP query.
    return getJSON("servers").then(function (v) {
      return { list: (v && Array.isArray(v.servers)) ? v.servers : [] };
    });
  }

  function serverRow(s) {
    var addr = esc(s.host) + (s.port && s.port !== 53735 ? ":" + esc(s.port) : "");
    var players = '<div class="players"><small>' + esc(s.maxPlayers) + " slots</small></div>";
    var plugins = (s.plugins || []).map(function (p) { return esc(p.name || p.id); }).join(", ");
    var facts = [
      "<span><b>Region</b> " + esc(REGIONS[s.region] || s.region) + "</span>",
      "<span><b>Rules</b> " + esc(RULES[s.rules] || s.rules) + "</span>",
      "<span><b>Plug-ins</b> " + (plugins || "None (stock EV Nova)") + "</span>",
      s.owner ? "<span><b>Host</b> " + esc(s.owner.name) + "</span>" : "",
      s.website && safeURL(s.website) ? '<span><a href="' + safeURL(s.website) + '" target="_blank" rel="noopener nofollow">Website</a></span>' : ""
    ].join("");
    return '<article class="server" data-region="' + esc(s.region) + '">' +
      "<div><h3>" + esc(s.name) + "</h3>" +
      (s.description ? "<p>" + esc(s.description) + "</p>" : "") +
      '<div class="facts">' + facts + "</div></div>" +
      '<div class="right">' + players + '<span class="addr" title="Paste this into Join in the game">' + addr + "</span>" +
      '<button class="btn btn-ghost sm" type="button" data-copy="' + addr + '">Copy address</button></div></article>';
  }

  function serverBrowser(box) {
    var listEl = box.querySelector(".server-list");
    var q = box.querySelector('input[type="search"]');
    var region = box.querySelector("select[name=region]");
    var note = box.querySelector("[data-status-note]");
    var data = [];

    function draw() {
      var term = (q && q.value || "").toLowerCase();
      var reg = region ? region.value : "";
      var shown = data.filter(function (s) {
        if (reg && s.region !== reg) return false;
        if (term && (s.name + " " + s.description + " " + s.host).toLowerCase().indexOf(term) < 0) return false;
        return true;
      }).sort(function (a, b) { return String(a.name).localeCompare(b.name); });
      if (!data.length) {
        listEl.innerHTML = '<div class="empty"><h3>No public servers listed yet</h3>' +
          "<p>The directory is brand new. Be the first: run a dedicated server and open a pull request to list it.</p>" +
          '<p><a class="btn btn-primary sm" href="dedicated-server.html">Host a server</a> <a class="btn btn-ghost sm" href="https://github.com/SirStig/NovaSwift-Plugins/tree/main/servers" target="_blank" rel="noopener">How listing works</a></p></div>';
        return;
      }
      listEl.innerHTML = shown.length ? shown.map(serverRow).join("")
        : '<div class="empty"><p>No servers match these filters.</p></div>';
    }

    listEl.addEventListener("click", function (e) {
      var b = e.target.closest("[data-copy]"); if (!b || !navigator.clipboard) return;
      navigator.clipboard.writeText(b.getAttribute("data-copy")).then(function () {
        b.textContent = "Copied"; setTimeout(function () { b.textContent = "Copy address"; }, 1500);
      });
    });
    [q, region].forEach(function (el) { if (el) el.addEventListener("input", draw); });

    loadServers().then(function (r) {
      data = r.list;
      if (note) note.textContent = "Who's online and the ping show up in the game's Multiplayer → Browse tab.";
      draw();
    }).catch(function () {
      listEl.innerHTML = '<div class="empty"><p>Couldn\'t load the server list. <a href="https://github.com/SirStig/NovaSwift-Plugins/blob/main/servers/servers.json" target="_blank" rel="noopener">View it on GitHub</a>.</p></div>';
    });
  }
  document.querySelectorAll("[data-servers]").forEach(serverBrowser);

  var FILTERS = [["all", "All"], ["tc", "Total conversions"], ["story", "Story"], ["ships", "Ships"],
                 ["gameplay", "Gameplay"], ["graphics", "Graphics"], ["patch", "Patches"]];

  function detailURL(p) { return "plugin.html?id=" + encodeURIComponent(p.id); }
  function hasTag(p, tag) {
    return (p.tags || []).some(function (t) { return String(t).toLowerCase() === tag; });
  }
  function kindClass(p) { return p.isTotalConversion ? "tc" : hasTag(p, "patch") ? "patch" : "mod"; }
  function byPopularity(a, b) {
    return ((b.featured ? 1 : 0) - (a.featured ? 1 : 0)) || ((b.popularity || 0) - (a.popularity || 0));
  }
  function img(url, cls) {
    var u = safeURL(url);
    return u ? '<img class="' + cls + '" src="' + u + '" alt="" loading="lazy" referrerpolicy="no-referrer" onerror="this.remove()" />' : "";
  }
  function initial(p) { return esc(String(p.name || "?").replace(/^the\s+/i, "").charAt(0).toUpperCase()); }

  /* The initial sits underneath, so a missing or broken image still leaves a tile. */
  function art(p) {
    var shot = (p.screenshotURLs || [])[0];
    return '<div class="art ' + kindClass(p) + '"><span>' + initial(p) + "</span>" +
      (shot ? img(shot, "shot-img") : img(p.iconURL, "icon-img")) +
      (p.isTotalConversion ? '<em>Total conversion</em>' : "") + "</div>";
  }

  function pluginCard(p) {
    return '<a class="plugin" href="' + detailURL(p) + '">' + art(p) +
      '<div class="body"><h3>' + esc(p.name) + "</h3>" +
      '<div class="by">' + esc(p.author || "Unknown") + "</div>" +
      "<p>" + esc(p.summary || "") + "</p></div></a>";
  }

  function catalogBrowser(box) {
    var grid = box.querySelector(".plugin-grid");
    var featured = box.querySelector("[data-featured]");
    var q = box.querySelector('input[type="search"]');
    var sort = box.querySelector("select[name=sort]");
    var chips = box.querySelector(".chips");
    var count = box.querySelector("[data-count-shown]");
    var all = [], filter = "all";

    function matches(p, f) {
      if (f === "all") return true;
      return f === "tc" ? !!p.isTotalConversion : hasTag(p, f);
    }

    function draw() {
      var term = (q.value || "").trim().toLowerCase();
      var how = sort.value;
      var shown = all.filter(function (p) {
        return matches(p, filter) &&
          (!term || (p.name + " " + p.author + " " + p.summary + " " + (p.tags || []).join(" ")).toLowerCase().indexOf(term) >= 0);
      });
      shown.sort(function (a, b) {
        if (how === "name") return String(a.name).localeCompare(b.name);
        if (how === "new") return String(b.updatedDate || b.addedDate || "").localeCompare(a.updatedDate || a.addedDate || "");
        return byPopularity(a, b);
      });
      featured.hidden = !(filter === "all" && !term && how === "popular");
      grid.innerHTML = shown.length ? shown.map(pluginCard).join("") : '<div class="empty"><p>No plug-ins match.</p></div>';
      count.textContent = shown.length;
    }

    getJSON("catalog").then(function (c) {
      all = (c && c.plugins) || [];
      var sorted = all.slice().sort(byPopularity);
      var picks = sorted.filter(function (p) { return p.featured; })
        .concat(sorted.filter(function (p) { return !p.featured && p.isTotalConversion; })).slice(0, 4);
      featured.querySelector(".plugin-row").innerHTML = picks.map(pluginCard).join("");
      chips.innerHTML = FILTERS.filter(function (f) { return all.some(function (p) { return matches(p, f[0]); }); })
        .map(function (f) {
          return '<button type="button" data-f="' + f[0] + '" aria-pressed="' + (f[0] === "all") + '">' + f[1] + "</button>";
        }).join("");
      chips.addEventListener("click", function (e) {
        var b = e.target.closest("button"); if (!b) return;
        filter = b.getAttribute("data-f");
        chips.querySelectorAll("button").forEach(function (x) { x.setAttribute("aria-pressed", String(x === b)); });
        draw();
      });
      [q, sort].forEach(function (el) { el.addEventListener("input", draw); });
      draw();
    }).catch(function () {
      grid.innerHTML = '<div class="empty"><p>Couldn\'t load the catalog. <a href="https://github.com/SirStig/NovaSwift-Plugins" target="_blank" rel="noopener">Browse it on GitHub</a>.</p></div>';
    });
  }
  document.querySelectorAll("[data-catalog]").forEach(catalogBrowser);

  /* Catalog descriptions are Markdown; only paragraphs, bold, code and links are rendered. */
  function prose(text) {
    return esc(text).split(/\n\s*\n/).map(function (para) {
      return "<p>" + para
        .replace(/\*\*([^*]+)\*\*/g, "<b>$1</b>")
        .replace(/`([^`]+)`/g, "<code>$1</code>")
        .replace(/\[([^\]]+)\]\((https:\/\/[^)\s]+)\)/g, '<a href="$2" target="_blank" rel="noopener nofollow">$1</a>')
        .replace(/\n/g, "<br />") + "</p>";
    }).join("");
  }

  function outLink(url, label, cls) {
    var u = safeURL(url);
    return u ? '<a class="btn ' + cls + '" href="' + u + '" target="_blank" rel="noopener nofollow">' + label + "</a>" : "";
  }

  function pluginDetail(box) {
    var body = box.querySelector("[data-plugin-body]");
    var id = new URLSearchParams(location.search).get("id");
    function fail(msg) {
      body.innerHTML = '<div class="empty"><p>' + msg + ' <a href="plugins.html">All plug-ins</a></p></div>';
    }
    getJSON("catalog").then(function (c) {
      var all = (c && c.plugins) || [];
      var p = all.filter(function (x) { return x.id === id; })[0];
      if (!p) return fail("That plug-in isn't in the catalog.");
      document.title = p.name + " · NOVA Swift";
      var shots = (p.screenshotURLs || []).map(safeURL).filter(Boolean);
      var needs = (p.dependencies || []).map(function (d) {
        var dep = all.filter(function (x) { return x.id === d; })[0];
        return dep ? '<a href="' + detailURL(dep) + '">' + esc(dep.name) + "</a>" : esc(d);
      }).join(", ");
      var facts = [["Version", esc(p.version)], ["Size", esc(mb(p.sizeBytes))],
                   ["Updated", esc(date(p.updatedDate || p.addedDate))], ["Needs", needs],
                   ["Tags", esc((p.tags || []).join(", "))]]
        .filter(function (f) { return f[1]; })
        .map(function (f) { return "<dt>" + f[0] + "</dt><dd>" + f[1] + "</dd>"; }).join("");

      body.innerHTML =
        '<header class="plugin-title"><div class="pic ' + kindClass(p) + '"><span>' + initial(p) + "</span>" + img(p.iconURL, "icon-img") + "</div>" +
        "<div><h1>" + esc(p.name) + '</h1><div class="by">by ' + esc(p.author || "unknown") +
        (p.isTotalConversion ? ' · <span class="badge warn">Total conversion</span>' : "") + "</div></div>" +
        '<div class="cta">' + outLink((p.downloadURLs || [])[0], "Download", "btn-primary") +
        outLink(p.homepageURL, "Website", "btn-ghost") + "</div></header>" +
        (shots.length ? '<div class="plugin-shots"><img class="main" src="' + shots[0] + '" alt="Screenshot of ' + esc(p.name) + '" referrerpolicy="no-referrer" />' +
          (shots.length > 1 ? '<div class="thumbs">' + shots.map(function (u, i) {
            return '<button type="button" aria-label="Screenshot ' + (i + 1) + '" aria-pressed="' + (i === 0) + '"><img src="' + u + '" alt="" referrerpolicy="no-referrer" /></button>';
          }).join("") + "</div>" : "") + "</div>" : "") +
        '<div class="plugin-info"><div>' + prose(p.description || p.summary || "") +
        "<p><b>Install:</b> in the game, open Plug-ins, search for <b>" + esc(p.name) + "</b> and press Get.</p></div>" +
        "<aside><dl>" + facts + "</dl>" + (p.license ? "<small>" + esc(p.license) + "</small>" : "") + "</aside></div>";

      var main = body.querySelector(".plugin-shots .main");
      body.querySelectorAll(".thumbs button").forEach(function (b, i, buttons) {
        b.addEventListener("click", function () {
          main.src = b.querySelector("img").src;
          buttons.forEach(function (x) { x.setAttribute("aria-pressed", String(x === b)); });
        });
      });
    }).catch(function () { fail("Couldn't load the catalog."); });
  }
  document.querySelectorAll("[data-plugin]").forEach(pluginDetail);

  var counters = document.querySelectorAll("[data-count]");
  if (counters.length) {
    var need = {};
    counters.forEach(function (el) { need[el.getAttribute("data-count")] = true; });
    if (need.plugins) getJSON("catalog").then(function (c) {
      document.querySelectorAll('[data-count="plugins"]').forEach(function (el) { el.textContent = ((c && c.plugins) || []).length; });
    }).catch(function () {});
    if (need.servers) loadServers().then(function (r) {
      var vals = { servers: r.list.length };
      Object.keys(vals).forEach(function (k) {
        document.querySelectorAll('[data-count="' + k + '"]').forEach(function (el) { el.textContent = vals[k]; });
      });
    }).catch(function () {});
  }
})();
