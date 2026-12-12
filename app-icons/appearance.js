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
  var saved = "";
  try { saved = localStorage.getItem(key) || ""; } catch (error) {}
  var selected = options.find(function (icon) { return icon.id === saved; }) || options[0];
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
    current: function () { return selected; },
    choose: function (id) {
      var choice = options.find(function (icon) { return icon.id === id; });
      if (!choice) return;
      selected = choice;
      try { localStorage.setItem(key, choice.id); } catch (error) {}
      updateLinks();
    }
  };
  updateLinks();
})();
