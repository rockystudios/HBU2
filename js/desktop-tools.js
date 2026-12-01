"use strict";
(() => {
  const $ = id => document.getElementById(id);
  const keys = { events: "hbu-calendar-events", desktop: "hbu-desktop-settings", weather: "hbu-weather-location" };
  const status = (id, message) => { $(id).textContent = message; };
  function read(key, fallback) {
    try {
      const value = localStorage.getItem(key);
      return value === null ? fallback : JSON.parse(value);
    } catch (error) {
      console.warn(`Could not read ${key}.`, error);
      return fallback;
    }
  }
  function save(key, value, statusId) {
    try {
      localStorage.setItem(key, JSON.stringify(value));
      status(statusId, "Saved on this device.");
      return true;
    } catch (error) {
      console.error(`Could not save ${key}.`, error);
      status(statusId, "Could not save on this device; changes last only until this page closes.");
      return false;
    }
  }
  function button(label, action) {
    const el = document.createElement("button");
    el.type = "button";
    el.className = "button";
    el.textContent = label;
    el.addEventListener("click", action);
    return el;
  }
  function listItem(text) {
    const li = document.createElement("li");
    const label = document.createElement("span");
    label.textContent = text;
    li.append(label);
    return li;
  }
  function download(blob, name) {
    const url = URL.createObjectURL(blob);
    const link = document.createElement("a");
    link.href = url;
    link.download = name;
    link.click();
    setTimeout(() => URL.revokeObjectURL(url), 1000);
  }

  const savedEvents = read(keys.events, []);
  let events = Array.isArray(savedEvents) ? savedEvents.filter(event =>
    event && typeof event.id === "string" && typeof event.title === "string" &&
    typeof event.when === "number" && Number.isFinite(event.when)) : [];
  function renderEvents() {
    const list = $("calendar-list");
    list.replaceChildren();
    events.sort((a, b) => a.when - b.when);
    for (const event of events) {
      const li = listItem(`${new Date(event.when).toLocaleString()} — ${event.title}`);
      li.append(button("Delete", () => {
        events = events.filter(item => item.id !== event.id);
        save(keys.events, events, "calendar-status");
        renderEvents();
        renderWidgets();
      }));
      list.append(li);
    }
  }
  $("calendar-form").addEventListener("submit", event => {
    event.preventDefault();
    const title = $("calendar-title").value.trim();
    const when = new Date($("calendar-date").value).getTime();
    if (!title || !Number.isFinite(when) || when <= Date.now()) {
      status("calendar-status", "Enter an event name and a future date and time.");
      return;
    }
    events.push({ id: crypto.randomUUID(), title, when, reminded: false });
    save(keys.events, events, "calendar-status");
    event.target.reset();
    renderEvents();
    renderWidgets();
  });
  function checkReminders() {
    const due = events.filter(event => !event.reminded && event.when <= Date.now());
    if (!due.length) return;
    for (const event of due) event.reminded = true;
    save(keys.events, events, "calendar-status");
    const notice = document.createElement("div");
    notice.setAttribute("role", "alert");
    notice.style.cssText = "position:fixed;right:16px;bottom:16px;z-index:10000;max-width:320px;padding:14px;border:1px solid #a855f7;border-radius:12px;background:#171021;color:white";
    notice.textContent = `Reminder: ${due.map(event => event.title).join(", ")}`;
    notice.append(button("Dismiss", () => notice.remove()));
    document.body.append(notice);
    renderWidgets();
  }

  const audio = $("music-audio");
  let tracks = [];
  let selectedTrack = -1;
  function clearMusic() {
    audio.pause();
    audio.removeAttribute("src");
    audio.load();
    for (const track of tracks) URL.revokeObjectURL(track.url);
    tracks = [];
    selectedTrack = -1;
    $("music-files").value = "";
    $("music-list").replaceChildren();
    status("music-status", "No tracks selected.");
  }
  function playTrack(index) {
    if (!tracks[index]) return;
    selectedTrack = index;
    audio.src = tracks[index].url;
    status("music-status", tracks[index].name);
    audio.play().catch(error => {
      console.warn("Audio playback failed.", error);
      status("music-status", "Could not play this track. Check the audio format and try again.");
    });
  }
  $("music-files").addEventListener("change", event => {
    const files = [...event.target.files];
    clearMusic();
    tracks = files.map(file => ({ name: file.name, url: URL.createObjectURL(file) }));
    for (const [index, track] of tracks.entries()) {
      const li = listItem(track.name);
      li.append(button("Play", () => playTrack(index)));
      $("music-list").append(li);
    }
    if (tracks.length) status("music-status", "Choose a track to play.");
  });
  audio.addEventListener("ended", () => {
    if (selectedTrack + 1 < tracks.length) playTrack(selectedTrack + 1);
  });
  audio.addEventListener("error", () => {
    if (audio.getAttribute("src")) status("music-status", "Could not load this audio file.");
  });
  window.addEventListener("pagehide", clearMusic);

  let location = read(keys.weather, null);
  let weatherText = "";
  let weatherRequest = 0;
  async function getJson(url) {
    const response = await fetch(url, { signal: AbortSignal.timeout(12000) });
    if (!response.ok) throw new Error(`Weather service returned ${response.status}`);
    return response.json();
  }
  async function loadWeather(place, saved = true) {
    const request = ++weatherRequest;
    status("weather-status", "Loading weather...");
    try {
      const url = new URL("https://api.open-meteo.com/v1/forecast");
      url.search = new URLSearchParams({ latitude: place.latitude, longitude: place.longitude, current: "temperature_2m,apparent_temperature,weather_code,wind_speed_10m", timezone: "auto" });
      const data = await getJson(url);
      if (request !== weatherRequest) return;
      const current = data.current;
      if (!current || !Number.isFinite(current.temperature_2m) || !Number.isFinite(current.apparent_temperature) || !Number.isFinite(current.wind_speed_10m)) throw new Error("Missing current weather");
      weatherText = `${place.name}: ${current.temperature_2m}°C`;
      $("weather-current").textContent = `${weatherText} · Feels like ${current.apparent_temperature}°C · Wind ${current.wind_speed_10m} km/h`;
      status("weather-status", saved ? "Current weather from Open-Meteo." : "Current weather loaded, but the location could not be saved.");
      renderWidgets();
    } catch (error) {
      if (request !== weatherRequest) return;
      console.warn("Weather lookup failed.", error);
      weatherText = "";
      $("weather-current").textContent = "";
      status("weather-status", "Weather unavailable. Check your connection and try again.");
      renderWidgets();
    }
  }
  $("weather-form").addEventListener("submit", async event => {
    event.preventDefault();
    const name = $("weather-city").value.trim();
    if (!name) { status("weather-status", "Enter a city name."); return; }
    const request = ++weatherRequest;
    $("weather-results").replaceChildren();
    status("weather-status", "Searching...");
    try {
      const url = new URL("https://geocoding-api.open-meteo.com/v1/search");
      url.search = new URLSearchParams({ name, count: "8", language: "en", format: "json" });
      const data = await getJson(url);
      if (request !== weatherRequest) return;
      const places = (Array.isArray(data.results) ? data.results : []).filter(place =>
        typeof place.name === "string" && Number.isFinite(place.latitude) && Number.isFinite(place.longitude));
      status("weather-status", places.length ? "Choose a location." : "No locations found.");
      for (const place of places) {
        const label = [place.name, place.admin1, place.country].filter(Boolean).join(", ");
        const li = listItem(label);
        li.append(button("Select", () => {
          location = { name: label, latitude: place.latitude, longitude: place.longitude };
          const saved = save(keys.weather, location, "weather-status");
          $("weather-results").replaceChildren();
          void loadWeather(location, saved);
        }));
        $("weather-results").append(li);
      }
    } catch (error) {
      if (request !== weatherRequest) return;
      console.warn("City search failed.", error);
      status("weather-status", "City search unavailable. Check your connection and try again.");
    }
  });

  const wallpapers = {
    midnight: "linear-gradient(135deg,#050510,#161b36)",
    aurora: "linear-gradient(135deg,#06162e,#124c4a,#25204e)",
    sunset: "linear-gradient(135deg,#260b29,#7b273b,#e17845)",
    stars: "radial-gradient(circle at 15% 30%,#fff 1px,transparent 2px),radial-gradient(circle at 70% 20%,#fff 1px,transparent 2px),radial-gradient(circle at 45% 70%,#fff 1px,transparent 2px),linear-gradient(135deg,#06051b,#27244a)"
  };
  const savedDesktop = read(keys.desktop, {});
  const settings = savedDesktop && typeof savedDesktop === "object" ? savedDesktop : {};
  const wallpaper = $("desktop-wallpaper");
  wallpaper.value = Object.hasOwn(wallpapers, settings.wallpaper) ? settings.wallpaper : "theme";
  for (const name of ["clock", "agenda", "weather"]) $(`desktop-${name}`).checked = settings[name] === true;
  let themeBackground = document.body.style.background;
  function applyWallpaper() {
    document.body.style.background = wallpapers[wallpaper.value] || themeBackground;
    document.body.style.backgroundAttachment = "fixed";
  }
  function themeChanged() {
    themeBackground = document.body.style.background;
    applyWallpaper();
  }
  function renderWidgets() {
    for (const name of ["clock", "agenda", "weather"]) $(`widget-${name}`).hidden = !$(`desktop-${name}`).checked;
    $("widget-clock").textContent = `🕒 ${new Date().toLocaleString([], { weekday: "short", hour: "numeric", minute: "2-digit" })}`;
    const next = events.find(event => event.when > Date.now());
    $("widget-agenda").textContent = next ? `📅 ${next.title} · ${new Date(next.when).toLocaleString()}` : "📅 No upcoming events";
    $("widget-weather").textContent = weatherText ? `🌤️ ${weatherText}` : "🌤️ Open Weather to choose a city";
  }
  function saveDesktop() {
    const value = { wallpaper: wallpaper.value };
    for (const name of ["clock", "agenda", "weather"]) value[name] = $(`desktop-${name}`).checked;
    save(keys.desktop, value, "desktop-status");
    applyWallpaper();
    renderWidgets();
  }
  wallpaper.addEventListener("change", saveDesktop);
  for (const name of ["clock", "agenda", "weather"]) $(`desktop-${name}`).addEventListener("change", saveDesktop);

  let database;
  function openDatabase() {
    return new Promise((resolve, reject) => {
      const request = indexedDB.open("hbu-local-files", 1);
      request.onupgradeneeded = () => request.result.createObjectStore("files", { keyPath: "id" });
      request.onsuccess = () => resolve(request.result);
      request.onerror = () => reject(request.error);
      request.onblocked = () => reject(new Error("Database upgrade blocked by another tab"));
    });
  }
  function fileTransaction(mode, operation) {
    return new Promise((resolve, reject) => {
      const transaction = database.transaction("files", mode);
      const request = operation(transaction.objectStore("files"));
      transaction.oncomplete = () => resolve(request.result);
      transaction.onerror = () => reject(transaction.error);
      transaction.onabort = () => reject(transaction.error || new Error("File operation aborted"));
    });
  }
  async function renderFiles() {
    const files = await fileTransaction("readonly", store => store.getAll());
    $("files-list").replaceChildren();
    for (const file of files) {
      const li = listItem(`${file.name} (${(file.blob.size / 1024).toFixed(1)} KB)`);
      li.append(button("Download", () => download(file.blob, file.name)));
      li.append(button("Delete", async () => {
        try {
          await fileTransaction("readwrite", store => store.delete(file.id));
          await renderFiles();
          status("files-status", "File removed from browser storage.");
        } catch (error) {
          console.error("Could not delete file.", error);
          status("files-status", "Could not delete file from browser storage.");
        }
      }));
      $("files-list").append(li);
    }
  }
  $("files-import").addEventListener("change", async event => {
    const files = [...event.target.files];
    event.target.value = "";
    if (!database) { status("files-status", "Browser file storage is unavailable."); return; }
    let imported = 0;
    try {
      for (const file of files) {
        if (file.size > 20 * 1024 * 1024) throw new Error(`${file.name} exceeds 20 MB`);
        await fileTransaction("readwrite", store => store.put({ id: crypto.randomUUID(), name: file.name, blob: file }));
        imported++;
      }
      await renderFiles();
      status("files-status", `Imported ${imported} file(s).`);
    } catch (error) {
      console.error("Could not import files.", error);
      status("files-status", `Imported ${imported} of ${files.length}. ${error.message || "Storage may be full."}`);
      try { await renderFiles(); } catch (refreshError) { console.error("Could not refresh file list.", refreshError); }
    }
  });
  $("files-export-notes").addEventListener("click", () => {
    try {
      const notes = localStorage.getItem("hbu-notes") || "";
      download(new Blob([notes], { type: "text/plain;charset=utf-8" }), "hbu-notes.txt");
      status("files-status", "Notes download started.");
    } catch (error) {
      console.error("Could not download notes.", error);
      status("files-status", "Could not download notes.");
    }
  });
  openDatabase().then(db => {
    database = db;
    db.onversionchange = () => { db.close(); database = null; status("files-status", "File storage changed in another tab. Reload to continue."); };
    return renderFiles();
  }).catch(error => {
    console.error("Browser file storage unavailable.", error);
    status("files-status", "Browser file storage is unavailable. Check browser permissions or storage space.");
  });

  window.hbuDesktopTools = { close: name => { if (name === "music-player") clearMusic(); }, themeChanged };
  renderEvents();
  applyWallpaper();
  renderWidgets();
  checkReminders();
  setInterval(() => { checkReminders(); renderWidgets(); }, 15000);
  if (location && typeof location.name === "string" && Number.isFinite(location.latitude) && Number.isFinite(location.longitude)) {
    $("weather-city").value = location.name;
    void loadWeather(location);
  }
})();
