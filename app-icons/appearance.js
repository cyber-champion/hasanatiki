(function () {
  "use strict";
  var key = "hasanatiki-app-icon";
  var options = [
    {id: "default", name: "Сабур и Асаль", small: "icon-192.png", large: "icon-512.png", touch: "apple-touch-icon.png", manifest: "manifest.webmanifest"},
    {id: "night", name: "Полумесяц"},
    {id: "book", name: "Книга"},
    {id: "pattern", name: "Орнамент"},
    {id: "asal", name: "Асаль"},
    {id: "sabur", name: "Сабур"},
    {id: "duo", name: "Сабур и Асаль в сказке"},
    {id: "honey", name: "Соты Асаль"},
    {id: "desert", name: "Сабур в пустыне"},
    {id: "garden", name: "Асаль в саду"},
    {id: "star", name: "Звезда Хасанатиков"},
    {id: "badge", name: "Значок Сабура"}
  ].map(function (icon) {
    if (icon.id === "default") return icon;
    return Object.assign(icon, {
      small: "app-icons/" + icon.id + "-192.png",
      large: "app-icons/" + icon.id + "-512.png",
      touch: "app-icons/" + icon.id + "-192.png",
      manifest: "manifest-" + icon.id + ".webmanifest"
    });
  });
  function findIcon(id) {
    return options.find(function (icon) { return icon.id === id; });
  }
  var startup = new URL(location.href);
  var fromApk = /^android-app:\/\/ru\.hasanatiki\.app(?:\/|$)/i.test(document.referrer);
  var nativeIcon = findIcon(startup.searchParams.get("apk-icon"));
  var openCatalog = startup.searchParams.has("apk-icon-catalog");
  var apkHelp = startup.searchParams.has("apk-icon-help");
  var saved = "";
  try {
    if (nativeIcon) sessionStorage.setItem("hasanatiki-apk-icon", nativeIcon.id);
    else nativeIcon = findIcon(sessionStorage.getItem("hasanatiki-apk-icon"));
    saved = localStorage.getItem(key) || "";
  } catch (error) {}
  if (startup.searchParams.has("apk-icon") || openCatalog || apkHelp) {
    ["apk-icon", "apk-icon-catalog", "apk-icon-help"].forEach(function (name) {
      startup.searchParams.delete(name);
    });
    try { history.replaceState(history.state, "", startup); } catch (error) {}
  }
  var selected = nativeIcon || findIcon(saved) || options[0];
  function setLink(rel, href) {
    var link = document.querySelector('link[rel="' + rel + '"]');
    if (!link) {
      link = document.createElement("link");
      link.rel = rel;
      document.head.appendChild(link);
    }
    link.setAttribute("href", href);
  }
  function updateLinks() {
    setLink("manifest", selected.manifest);
    setLink("icon", selected.small);
    setLink("apple-touch-icon", selected.touch);
  }
  window.appAppearance = {
    options: options,
    openWith: selected.id,
    nativePicker: !!nativeIcon,
    fromApk: fromApk,
    openCatalog: openCatalog || apkHelp,
    apkHelp: apkHelp,
    nativeLink: function (icon) {
      var fallback = new URL(location.href);
      fallback.searchParams.set("apk-icon-help", "1");
      return "intent://icon/" + icon.id + "?route=" + encodeURIComponent(location.hash.slice(1)) +
        "#Intent;scheme=hasanatiki;package=ru.hasanatiki.app;S.browser_fallback_url=" +
        encodeURIComponent(fallback.href) + ";end";
    },
    current: function () { return selected; },
    choose: function (id) {
      var choice = findIcon(id);
      if (!choice) return;
      selected = choice;
      try { localStorage.setItem(key, choice.id); } catch (error) {}
      updateLinks();
    }
  };
  updateLinks();
})();
