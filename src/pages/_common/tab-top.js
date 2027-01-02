/*
 * The top page of a tab, in three faces behind one row of words: 今 (what is looked at every day), 設計図 (what the tab is
 * for, how the work goes round, the way to the design page) and ページ一覧 (every page of the tab). The name and that row
 * are all that every tab shares, and they scroll away with the page. A page does not name this file: toc-sidebar.js, which
 * every page reads, loads it on the top page of a tab.
 * 今 shows the page's own content. A page with none of its own shows where the tab stands (done / not yet / next) there, and
 * a page that has its own shows that standing under 設計図.
 * What it reads:
 *   `<tab>/top.json`          written by the tab: {"what", "flow", "flow_title", "waiting", "next", "open", "done", "numbers", "updated"}
 *                             (the form and its check: .claude/skills/explainer-pages/scripts/tab_top.py)
 *   `pages/_toc.json`         its `design`: the purpose written on the tier's design page, used when `what` is left out, so
 *                             that the sentence stands in one place (the page server lets a page read this list, not the
 *                             design page's own file)
 * The nodes of the page stay where they are and are only hidden, so that a page's own scripts find what they look for.
 * The face is kept in the address (`#tt-design`), so that the way back and a link to a face work.
 * Nothing is written back. What is not written is left out; a tab with nothing of its standing says so in one line.
 * Colours are the page's own --bg, --fg, --line, --link, --card and --muted.
 */
(function () {
  "use strict";

  var DESIGN_PAGE = "design/index.html";
  var LIST_FILE = "_toc.json";
  /** the boxes of the state, what the reader has to answer first: the key in top.json and the caption */
  var WAITING = ["waiting", "あなたの返事を待っている事"];
  var COLUMNS = [["next", "次にやる事"], ["open", "まだの事"], ["done", "できた事"]];
  var FLOW_CAPTION = "仕事の流れ";
  /** a tab with no more pages than this shows them once, in its list, and not again as the newest */
  var FEW_PAGES_MAX = 6;
  /** the faces, in the order of the row: the key (also the end of its address) and the word pressed */
  var FACES = [["now", "今"], ["design", "設計図"], ["pages", "ページ一覧"]];
  var ADDRESS = "#tt-";
  var FACE_MARK = "data-tt-face";
  /** the page that lists the tabs of the tier, as a tab's top page names it */
  var TIER_TOP = "../index.html";
  var NOT_WRITTEN = "まだ書かれていません";

  var CSS = [
    ".tt{--tt-fg:var(--fg,CanvasText);--tt-muted:var(--muted,color-mix(in srgb,var(--tt-fg) 65%,transparent));--tt-line:var(--line,color-mix(in srgb,var(--tt-fg) 22%,transparent));",
    "--tt-card:var(--card,color-mix(in srgb,var(--tt-fg) 4%,transparent));--tt-link:var(--link,LinkText);margin:12px 0 32px;font:15px/1.65 system-ui,sans-serif;color:var(--tt-fg);}",
    ".tt *{box-sizing:border-box;} .tt a{color:var(--tt-link);}",
    ".tt-what{margin:0 0 16px;font-size:16px;}",
    ".tt-cap{margin:0 0 6px;font-size:12.5px;font-weight:700;color:var(--tt-muted);}",
    ".tt-flow{display:flex;flex-wrap:wrap;align-items:stretch;gap:8px 0;margin:0 0 18px;padding:0;list-style:none;}",
    ".tt-flow li{display:flex;align-items:center;margin:0;flex:1 1 130px;min-width:130px;}",
    ".tt-box{flex:1;align-self:stretch;display:flex;flex-direction:column;justify-content:center;padding:10px 12px;border:1px solid var(--tt-line);border-radius:10px;background:var(--tt-card);text-align:center;}",
    "a.tt-box{text-decoration:none;color:inherit;border-color:var(--tt-link);} a.tt-box b{color:var(--tt-link);}",
    ".tt-box b{font-size:14.5px;} .tt-box small{display:block;font-size:12.5px;line-height:1.45;color:var(--tt-muted);}",
    ".tt-flow li+li::before{content:\"→\";flex:none;width:26px;text-align:center;color:var(--tt-muted);font-size:17px;}",
    // on a phone the steps stand one under another: a row that breaks leaves arrows at its head and boxes of uneven width
    "@media (max-width:640px){.tt-flow{flex-direction:column;gap:0;} .tt-flow li{flex:none;flex-direction:column;align-items:stretch;} .tt-flow li+li::before{content:\"↓\";width:auto;line-height:1.5;}}",
    ".tt-numbers{display:flex;flex-wrap:wrap;gap:10px;margin:0 0 18px;padding:0;list-style:none;}",
    ".tt-numbers li{flex:1 1 130px;margin:0;padding:8px 12px;border:1px solid var(--tt-line);border-radius:10px;background:var(--tt-card);}",
    ".tt-numbers b{display:block;font-size:21px;line-height:1.3;} .tt-numbers small{color:var(--tt-muted);font-size:12.5px;}",
    ".tt-now{display:grid;grid-template-columns:repeat(auto-fit,minmax(min(100%,220px),1fr));gap:10px;margin:0 0 10px;}",
    ".tt-col{padding:10px 14px;border:1px solid var(--tt-line);border-radius:10px;background:var(--tt-card);}",
    ".tt-col ul{margin:0;padding-left:18px;} .tt-col li{margin:4px 0;} .tt-col p{margin:0;color:var(--tt-muted);}",
    ".tt-design{display:flex;align-items:baseline;gap:10px;padding:12px 16px;border:1.5px solid var(--tt-link);border-radius:10px;text-decoration:none;background:var(--tt-card);}",
    ".tt-design b{font-size:16px;flex:none;} .tt-design span{color:var(--tt-muted);font-size:13.5px;}",
    ".tt-waiting{margin:0 0 10px;border:2px solid var(--tt-link);} .tt-waiting .tt-cap{color:var(--tt-link);}",
    ".tt-date{margin:0 0 22px;text-align:right;font-size:12.5px;color:var(--tt-muted);}",
    ".tt-row{display:flex;gap:4px;margin:0 0 20px;border-bottom:1px solid var(--line,GrayText);font:15px/1.4 system-ui,sans-serif;}",
    ".tt-row a{padding:11px 14px;margin-bottom:-1px;border-bottom:3px solid transparent;color:var(--muted,inherit);text-decoration:none;white-space:nowrap;}",
    ".tt-row a[aria-current]{border-bottom-color:var(--link,LinkText);color:var(--fg,CanvasText);font-weight:700;}",
    ".tt-away,.tt-few [data-toc-new]{display:none!important;} [data-toc-pages]>h2:first-child{display:none;}",
    /* the list of pages below the head reads the same on every tab */
    "[data-toc-pages]{font:15px/1.65 system-ui,sans-serif;} [data-toc-pages] h2{font-size:18px;margin:28px 0 8px;padding-bottom:4px;border-bottom:1px solid var(--line,GrayText);}",
    "[data-toc-pages] h3{font-size:15.5px;margin:16px 0 4px;} [data-toc-pages] ul{margin:0;padding-left:20px;} [data-toc-pages] li{margin:4px 0;}",
    "[data-toc-new] p{font-size:13px;font-weight:700;margin:8px 0 2px;} [data-toc-new] small{margin-left:8px;color:var(--muted,GrayText);}",
    "[data-toc-new] ol{list-style:none;margin:0 0 8px;padding-left:20px;}"
  ].join("");

  function element(tag, className, content) {
    var node = document.createElement(tag);
    if (className) { node.className = className; }
    if (content !== undefined) { node.textContent = content; }
    return node;
  }

  /** The JSON at url, or null when it is not there or does not read. */
  function readJson(url) {
    return fetch(url, { cache: "no-cache" })
      .then(function (answer) { return answer.ok ? answer.json() : null; })
      .catch(function () { return null; });
  }

  /** One line of top.json: a string, or {"text", "href"} for a line that leads to a page. */
  function lineNode(line) {
    if (typeof line === "string") { return document.createTextNode(line); }
    var link = element("a", "", line.text);
    link.href = line.href;
    return link;
  }

  function flowList(flow) {
    var list = element("ol", "tt-flow");
    flow.forEach(function (step) {
      var box = element(step.href ? "a" : "div", "tt-box");
      if (step.href) { box.href = step.href; }
      box.appendChild(element("b", "", step.name));
      if (step.note) { box.appendChild(element("small", "", step.note)); }
      list.appendChild(element("li")).appendChild(box);
    });
    return list;
  }

  function numberList(numbers) {
    var list = element("ul", "tt-numbers");
    numbers.forEach(function (number) {
      var item = element("li");
      item.appendChild(element("b", "", number.value));
      item.appendChild(element("small", "", number.label));
      list.appendChild(item);
    });
    return list;
  }

  function stateBox(caption, lines) {
    var box = element("div", "tt-col");
    box.appendChild(element("div", "tt-cap", caption));
    var list = element("ul");
    lines.forEach(function (line) { list.appendChild(element("li")).appendChild(lineNode(line)); });
    box.appendChild(list);
    return box;
  }

  /** Where the tab stands. A box with no lines is left out; what waits for the reader stands over the others. */
  function stateBoxes(top) {
    var all = element("div");
    if ((top[WAITING[0]] || []).length) {
      all.appendChild(stateBox(WAITING[1], top[WAITING[0]])).classList.add("tt-waiting");
    }
    var row = all.appendChild(element("div", "tt-now"));
    COLUMNS.forEach(function (column) {
      if ((top[column[0]] || []).length) { row.appendChild(stateBox(column[1], top[column[0]])); }
    });
    if (!row.children.length) { row.appendChild(element("p", "tt-date", "今の進みは" + NOT_WRITTEN)); }
    return all;
  }

  function designCard(url) {
    var card = element("a", "tt-design");
    card.href = url;
    card.appendChild(element("b", "", "くわしい設計図 ›"));
    card.appendChild(element("span", "", "どう出来ていて、どこが弱いか"));
    return card;
  }

  function caption(words) { return element("div", "tt-cap", words); }

  /** Which face a child of the page's root belongs to, or null for what stands above the row or is not shown. */
  function faceOf(node, title) {
    if (node === title || /^(SCRIPT|STYLE|TEMPLATE)$/.test(node.tagName)) { return null; }
    if (node.hasAttribute("data-toc-pages") || node.querySelector("[data-toc-pages]")) { return "pages"; }
    return "now";
  }

  function start() {
    var folder = new URL(".", location.href);
    var style = element("style");
    style.textContent = CSS;
    document.head.appendChild(style);

    var root = document.querySelector("main") || document.body;
    var title = root.querySelector("h1");
    // the path of the tier is a word of the machine, not of the reader; the way to the other tabs goes with the list of pages
    var others = root.querySelector(':scope > nav a[href="' + TIER_TOP + '"]');
    root.querySelectorAll(":scope > p.sub").forEach(function (line) { line.classList.add("tt-away"); });
    if (others) { others.closest("nav").classList.add("tt-away"); }
    var hasOwn = false;
    Array.prototype.forEach.call(root.children, function (node) {
      var face = node.classList.contains("tt-away") ? null : faceOf(node, title);
      if (face) { node.setAttribute(FACE_MARK, face); }
      if (face === "now") { hasOwn = true; }
    });

    var row = element("nav", "tt-row");
    row.setAttribute("aria-label", "このタブの面");
    FACES.forEach(function (face) {
      var link = element("a", "", face[1]);
      link.href = ADDRESS + face[0];
      row.appendChild(link);
    });
    if (title) { title.insertAdjacentElement("afterend", row); } else { root.insertBefore(row, root.firstChild); }

    function panel(face) {
      var node = element("section", "tt");
      node.setAttribute(FACE_MARK, face);
      root.appendChild(node);
      return node;
    }
    var design = panel("design");
    if (others) {
      var way = element("a", "", "ほかのタブのページ ›");
      way.href = TIER_TOP;
      panel("pages").appendChild(element("p")).appendChild(way);
    }
    root.classList.toggle("tt-few", root.querySelectorAll("[data-toc-pages] a[href]").length <= FEW_PAGES_MAX);
    var standing = hasOwn ? element("div") : panel("now");

    /** Shows the face of the address: its own, or the one that holds the place the address names. */
    function show() {
      var named = location.hash.indexOf(ADDRESS) === 0 ? location.hash.slice(ADDRESS.length) : "";
      var target = !named && location.hash.length > 1 && document.getElementById(decodeURIComponent(location.hash.slice(1)));
      var holder = target && target.closest("[" + FACE_MARK + "]");
      var face = named || (holder && holder.getAttribute(FACE_MARK)) || "now";
      root.querySelectorAll(":scope > [" + FACE_MARK + "]").forEach(function (node) {
        node.classList.toggle("tt-away", node.getAttribute(FACE_MARK) !== face);
      });
      row.querySelectorAll("a").forEach(function (link) {
        if (link.getAttribute("href") === ADDRESS + face) { link.setAttribute("aria-current", "page"); }
        else { link.removeAttribute("aria-current"); }
      });
      // a drawing that measures its place could not while it was hidden
      window.dispatchEvent(new Event("resize"));
    }
    window.addEventListener("hashchange", show);
    show();

    Promise.all([readJson(new URL("top.json", folder)), readJson(new URL("../" + LIST_FILE, folder))]).then(function (read) {
      var top = read[0] || {};
      var listed = read[1] && read[1].design;
      if (top.numbers && top.numbers.length) { standing.appendChild(numberList(top.numbers)); }
      if (hasOwn) { standing.appendChild(caption("今の進み")); }
      standing.appendChild(stateBoxes(top));
      if (top.updated) { standing.appendChild(element("p", "tt-date", top.updated + " に確かめた")); }

      design.appendChild(caption("何をする所か"));
      design.appendChild(element("p", "tt-what", top.what || (listed && listed.purpose) || NOT_WRITTEN));
      if (top.flow && top.flow.length) {
        design.appendChild(caption(top.flow_title || FLOW_CAPTION));
        design.appendChild(flowList(top.flow));
      }
      if (hasOwn) { design.appendChild(standing); }
      if (listed) { design.appendChild(designCard(new URL("../" + DESIGN_PAGE, folder).href)); }
    });
  }

  start();
})();
