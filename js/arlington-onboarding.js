(() => {
  "use strict";

  const CONFIG = {
    endpoint: "https://ipwho.is/",
    center: { latitude: 38.87997, longitude: -77.10677 },
    radiusKm: 25,
    storageKey: "hbu-arlington-school-v1",
    schools: ["HB-Woodlawn", "Swanson", "Kenmore", "Barrett"]
  };

  const style = document.createElement("style");
  style.textContent = `
    #hbu-region-gate {
      position: fixed;
      inset: 0;
      z-index: 2147483000;
      display: grid;
      place-items: center;
      overflow-y: auto;
      padding: 24px;
      color: #f7f3ff;
      background:
        radial-gradient(ellipse at 80% 10%, rgba(116, 50, 196, .22), transparent 35rem),
        #090711;
      font: 15px/1.55 Inter, ui-sans-serif, system-ui, -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif;
    }
    #hbu-region-gate * { box-sizing: border-box; }
    #hbu-region-gate .hbu-gate-card {
      width: min(100%, 480px);
      padding: 30px;
      border: 1px solid rgba(190, 160, 255, .25);
      border-radius: 22px;
      background: #100e1b;
      box-shadow: 0 24px 90px rgba(0,0,0,.45), 0 0 45px rgba(168,85,247,.12);
    }
    #hbu-region-gate .hbu-gate-brand {
      display: inline-flex;
      align-items: center;
      gap: 10px;
      margin-bottom: 20px;
      font-size: 13px;
      font-weight: 850;
      letter-spacing: 1.7px;
      color: #d7b4ff;
      text-transform: uppercase;
    }
    #hbu-region-gate .hbu-gate-mark {
      display: grid;
      width: 34px;
      height: 34px;
      place-items: center;
      border-radius: 11px;
      color: white;
      background: linear-gradient(145deg, #c084fc, #7c3aed);
      font-size: 18px;
    }
    #hbu-region-gate h1 {
      margin: 0 0 10px;
      font-size: clamp(27px, 6vw, 36px);
      line-height: 1.1;
      letter-spacing: -1.3px;
    }
    #hbu-region-gate p { margin: 0 0 18px; color: #aaa2b8; }
    #hbu-region-gate label {
      display: block;
      margin: 18px 0 8px;
      color: #ded5ed;
      font-size: 13px;
      font-weight: 750;
    }
    #hbu-region-gate select {
      width: 100%;
      min-height: 48px;
      padding: 0 13px;
      border: 1px solid rgba(190,160,255,.25);
      border-radius: 11px;
      color: #f7f3ff;
      background: #151222;
      font: inherit;
    }
    #hbu-region-gate button {
      width: 100%;
      min-height: 47px;
      margin-top: 15px;
      border: 0;
      border-radius: 11px;
      color: white;
      background: linear-gradient(105deg, #a855f7, #8b5cf6);
      font: inherit;
      font-weight: 800;
      cursor: pointer;
    }
    #hbu-region-gate button:disabled { opacity: .45; cursor: not-allowed; }
    #hbu-region-gate .hbu-gate-note {
      margin-top: 18px;
      padding: 12px;
      border: 1px solid rgba(190,160,255,.14);
      border-radius: 10px;
      color: #aaa2b8;
      background: rgba(255,255,255,.025);
      font-size: 12px;
    }
    #hbu-region-gate .hbu-gate-status {
      min-height: 24px;
      margin-top: 15px;
      color: #d7b4ff;
      font-size: 13px;
    }
    #hbu-region-gate .hbu-gate-error { color: #ffb4bf; }
  `;
  document.head.append(style);

  const gate = document.createElement("div");
  gate.id = "hbu-region-gate";
  gate.setAttribute("role", "dialog");
  gate.setAttribute("aria-modal", "true");
  gate.setAttribute("aria-labelledby", "hbu-gate-title");
  gate.innerHTML = `
    <section class="hbu-gate-card">
      <div class="hbu-gate-brand"><span class="hbu-gate-mark">H</span> HBU LOCAL</div>
      <h1 id="hbu-gate-title">Checking your region…</h1>
      <p id="hbu-gate-description">HBU Local is currently intended for people in the Arlington, Virginia area.</p>
      <div id="hbu-gate-content" aria-live="polite">
        <div class="hbu-gate-status" id="hbu-gate-status">Checking approximate location from your internet connection…</div>
      </div>
      <div class="hbu-gate-note">
        Location is estimated from your IP address using a rough 25 km radius around central Arlington. It can be wrong, especially with VPNs or mobile networks.
        Your IP address is sent to ipwho.is for the lookup; HBU does not save the returned IP address or coordinates.
        Choosing a school is self-reported and does not verify enrollment or identity.
      </div>
    </section>
  `;
  document.body.append(gate);

  const title = gate.querySelector("#hbu-gate-title");
  const description = gate.querySelector("#hbu-gate-description");
  const content = gate.querySelector("#hbu-gate-content");
  const status = gate.querySelector("#hbu-gate-status");

  function distanceKm(a, b) {
    const radians = degrees => degrees * Math.PI / 180;
    const dLat = radians(b.latitude - a.latitude);
    const dLon = radians(b.longitude - a.longitude);
    const lat1 = radians(a.latitude);
    const lat2 = radians(b.latitude);
    const h = Math.sin(dLat / 2) ** 2 +
      Math.cos(lat1) * Math.cos(lat2) * Math.sin(dLon / 2) ** 2;
    return 6371 * 2 * Math.atan2(Math.sqrt(h), Math.sqrt(1 - h));
  }

  function showSchoolPicker(savedSchool) {
    title.textContent = "Welcome to HBU Local";
    description.textContent = "Choose the Arlington-area school community you want to join.";
    content.innerHTML = `
      <label for="hbu-gate-school">Which school do you go to?</label>
      <select id="hbu-gate-school">
        <option value="">Select your school…</option>
        ${CONFIG.schools.map(school => `<option value="${school}">${school}</option>`).join("")}
      </select>
      <button id="hbu-gate-continue" type="button" disabled>Continue to HBU</button>
      <div class="hbu-gate-status" id="hbu-gate-status" aria-live="polite"></div>
    `;

    const select = content.querySelector("#hbu-gate-school");
    const continueButton = content.querySelector("#hbu-gate-continue");
    const nextStatus = content.querySelector("#hbu-gate-status");

    if (CONFIG.schools.includes(savedSchool)) select.value = savedSchool;
    continueButton.disabled = !select.value;

    select.addEventListener("change", () => {
      continueButton.disabled = !select.value;
      nextStatus.textContent = "";
    });

    continueButton.addEventListener("click", () => {
      const school = select.value;
      if (!CONFIG.schools.includes(school)) {
        nextStatus.textContent = "Please choose one of the listed schools.";
        nextStatus.className = "hbu-gate-status hbu-gate-error";
        return;
      }

      try {
        localStorage.setItem(CONFIG.storageKey, school);
      } catch (error) {
        nextStatus.textContent = "Your browser blocked local storage. Please enable it to continue.";
        nextStatus.className = "hbu-gate-status hbu-gate-error";
        return;
      }

      gate.remove();
      style.remove();
      document.documentElement.dataset.hbuSchool = school;
      window.dispatchEvent(new CustomEvent("hbu:school-selected", { detail: { school } }));
    });
  }

  function showOutsideRegion() {
    title.textContent = "HBU Local isn't available in your region yet";
    description.textContent = "HBU Local is currently limited to the Arlington, Virginia area.";
    content.innerHTML = `
      <div class="hbu-gate-status">Our approximate IP-location check placed this connection outside the current service area.</div>
      <button id="hbu-gate-retry" type="button">Check again</button>
    `;
    content.querySelector("#hbu-gate-retry").addEventListener("click", checkRegion);
  }

  async function checkRegion() {
    title.textContent = "Checking your region…";
    description.textContent = "HBU Local is currently intended for people in the Arlington, Virginia area.";
    content.innerHTML = '<div class="hbu-gate-status" id="hbu-gate-status" aria-live="polite">Checking approximate location from your internet connection…</div>';

    try {
      const response = await fetch(CONFIG.endpoint, {
        method: "GET",
        headers: { Accept: "application/json" },
        cache: "no-store",
        signal: AbortSignal.timeout(8000)
      });
      if (!response.ok) throw new Error("The location service returned HTTP " + response.status);
      const location = await response.json();

      if (!location.success || location.country_code !== "US" ||
          !Number.isFinite(Number(location.latitude)) ||
          !Number.isFinite(Number(location.longitude))) {
        throw new Error("The location service could not estimate this connection's region.");
      }

      const distance = distanceKm(CONFIG.center, {
        latitude: Number(location.latitude),
        longitude: Number(location.longitude)
      });

      if (distance <= CONFIG.radiusKm) {
        let savedSchool = "";
        try { savedSchool = localStorage.getItem(CONFIG.storageKey) || ""; } catch (error) {}
        showSchoolPicker(savedSchool);
      } else {
        showOutsideRegion();
      }
    } catch (error) {
      title.textContent = "We couldn't check your region";
      description.textContent = "The location check did not complete, so HBU has not made an access decision.";
      content.innerHTML = `
        <div class="hbu-gate-status hbu-gate-error">${String(error.message || error)}</div>
        <button id="hbu-gate-retry" type="button">Try again</button>
      `;
      content.querySelector("#hbu-gate-retry").addEventListener("click", checkRegion);
    }
  }

  checkRegion();
})();