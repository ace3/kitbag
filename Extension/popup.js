const byId = (id) => document.getElementById(id);
const main = byId("main"), form = byId("form"), note = byId("note");
let tab;

// Starts the helper in SSH Editor for one question.
async function ask(request, fields = {}) {
  let answer;
  try {
    answer = await chrome.runtime.sendNativeMessage("io.github.ace3.ssheditor", { request, url: tab?.url ?? "", ...fields });
  } catch {
    throw new Error("Chrome can’t reach SSH Editor. Turn on “Fill logins in Chrome” on its Passwords page.");
  }
  if (answer?.error) throw new Error(answer.error);
  return answer ?? {};
}

function say(text, isProblem = false) {
  note.textContent = text;
  note.classList.toggle("problem", isProblem);
}

// Shows what went wrong instead of failing in silence.
const handled = (action) => async (event) => {
  event?.preventDefault();
  say("");
  try { await action(); } catch (error) { say(error.message, true); }
};

function button(title, action, className = "") {
  const element = document.createElement("button");
  element.type = "button";
  element.textContent = title;
  element.className = className;
  element.addEventListener("click", handled(action));
  return element;
}

function message(text, ...buttons) {
  const paragraph = document.createElement("p");
  paragraph.textContent = text;
  main.replaceChildren(paragraph, ...buttons);
}

async function fill(login, isNew = false) {
  const origin = new URL(tab.url).origin;
  const results = await chrome.scripting.executeScript({ target: { tabId: tab.id, allFrames: true }, func: fillPage, args: [origin, login, isNew] });
  if (results.some((result) => result.result?.filled?.length)) return window.close();
  if (results.some((result) => result.frameId === 0 && result.result?.moved)) throw new Error("The page changed meanwhile. Open this again.");
  say(isNew ? "Saved. There is no field to fill on this page." : "There is no field to fill on this page. You can copy the values instead.");
}

function show(login) {
  const card = document.createElement("div");
  card.className = "login";
  const choose = button("", async () => {
    const values = await ask("fill", { id: login.id });
    if (values.state) return load();
    await fill(values);
  });
  const name = document.createElement("span");
  name.textContent = login.username || "No username";
  choose.append(login.title || "Login", name);
  choose.setAttribute("aria-label", `Fill ${login.title}, ${login.username}`);
  const copies = document.createElement("div");
  copies.className = "copy";
  const fields = [["username", "Copy username"], ["password", "Copy password"], ...(login.hasCode ? [["code", "Copy code"]] : [])];
  for (const [field, title] of fields) {
    copies.append(button(title, async () => {
      const answer = await ask("copy", { id: login.id, field });
      if (answer.state) return load();
      say("Copied. The clipboard is cleared after a minute.");
    }, "link"));
  }
  card.append(choose, copies);
  return card;
}

async function load() {
  form.hidden = true;
  main.hidden = false;
  byId("new").hidden = true;
  const answer = await ask("logins");
  if (answer.state === "closed") return message("SSH Editor isn’t open.", button("Open SSH Editor", async () => { await ask("open"); window.close(); }, "primary"));
  if (answer.state === "locked") return message("The vault is locked.", button("Unlock in SSH Editor", async () => { await ask("unlock"); window.close(); }, "primary"));
  byId("site").textContent = answer.site;
  byId("new").hidden = false;
  if (!answer.logins.length) return message("No login for this site.");
  main.replaceChildren(...answer.logins.map(show));
  main.querySelector("button").focus();
}

byId("new").addEventListener("click", () => {
  main.hidden = true;
  form.hidden = false;
  byId("new").hidden = true;
  say("");
  byId("title").value = byId("site").textContent;
  byId("username").focus();
});
byId("cancel").addEventListener("click", handled(load));
form.addEventListener("submit", handled(async () => {
  const answer = await ask("add", { title: byId("title").value, username: byId("username").value.trim(), password: byId("password").value });
  if (answer.state) return load();
  form.reset();
  await load();
  await fill(answer, true);
}));

handled(async () => {
  [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
  // Chrome's own pages have no logins, and no extension may change them.
  if (!/^https?:/.test(tab?.url ?? "")) return message("This page isn’t a website.");
  await load();
})();
