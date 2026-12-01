"use strict";
const form = document.querySelector("#browse");
const address = document.querySelector("#address");
const button = document.querySelector("#go");
const status = document.querySelector("#status");
let frame;

form.addEventListener("submit", event => {
  event.preventDefault();
  if (!frame) return;
  try {
    const url = new URL(address.value.trim());
    if (!["http:", "https:"].includes(url.protocol) || url.username || url.password) {
      throw new Error("Enter an HTTP or HTTPS address without embedded credentials.");
    }
    status.textContent = `Opening ${url.hostname}...`;
    frame.go(url.href);
  } catch (error) {
    status.textContent = error instanceof TypeError ? "Enter a complete URL, starting with https://." : error.message;
  }
});

async function initialize() {
  try {
    const controller = await initBootstrap();
    frame = controller.createFrame(document.querySelector("#site"), {
      plugins: [new $scramjetUtils.UrlWatcherPlugin(url => {
        address.value = String(url);
        status.textContent = "";
      })]
    });
    button.disabled = false;
    status.textContent = "Enter a website address.";
  } catch (error) {
    console.error("Could not start proxy.", error);
    status.textContent = "Could not start the proxy. Use HTTPS and check the server connection.";
  }
}
void initialize();
