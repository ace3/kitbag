// Runs once inside the page, only after a click in the popup. It types into the fields that are there and leaves nothing
// behind: no icons, no listeners, and it never sends the form.
// Everything it needs is inside, because Chrome copies the function into the page.
function fillPage(origin, login, isNew) {
  // The page may have changed since the click.
  if (location.origin !== origin) return { moved: true };

  const inputs = [];
  (function collect(root) {
    for (const element of root.querySelectorAll("*")) {
      if (element instanceof HTMLInputElement) inputs.push(element);
      if (element.shadowRoot) collect(element.shadowRoot);
    }
  })(document);
  const canType = (input) => {
    if (input.disabled || input.readOnly) return false;
    const box = input.getBoundingClientRect();
    return box.width > 4 && box.height > 4 && input.checkVisibility({ opacityProperty: true, visibilityProperty: true });
  };
  const usable = inputs.filter(canType);
  const words = (input) => `${input.name} ${input.id} ${input.autocomplete} ${input.placeholder} ${input.getAttribute("aria-label") ?? ""}`.toLowerCase();
  const isText = (input) => ["text", "email", "tel", "number", ""].includes(input.type);
  const isCode = (input) => (isText(input) || input.type === "password")
    && (input.autocomplete === "one-time-code" || /\b(otp|totp|2fa|mfa)\b|one.?time|verification.?code|auth(entication)?.?code|[_-](otp|totp|2fa|mfa)|(otp|totp|2fa|mfa)[_-]/.test(words(input)));

  const type = (input, value) => {
    input.focus();
    // Sites built with React only notice a value set this way.
    Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value").set.call(input, value);
    input.dispatchEvent(new InputEvent("input", { bubbles: true, composed: true, inputType: "insertText", data: value }));
    input.dispatchEvent(new Event("change", { bubbles: true }));
  };

  const filled = [];
  const codes = usable.filter(isCode);
  const passwords = usable.filter((input) => input.type === "password" && !codes.includes(input));
  // A login page has one password field. With more, the current one is wanted, unless the login is new.
  const targets = isNew ? passwords.filter((input) => input.autocomplete !== "current-password")
    : [passwords.find((input) => input.autocomplete === "current-password") ?? passwords.find((input) => input.autocomplete !== "new-password")].filter(Boolean);

  const names = usable.filter((input) => isText(input) && !codes.includes(input));
  let name = names.find((input) => input.autocomplete.split(" ").includes("username"));
  const first = targets[0];
  if (!name && first) {
    // The last text field before the password, in the same form.
    name = names.filter((input) => input.form === first.form && input.compareDocumentPosition(first) & Node.DOCUMENT_POSITION_FOLLOWING).pop();
  }
  // Many sites ask for the name on a page of its own. Only a field that says so counts there, not a search field.
  if (!name && !passwords.length) name = names.find((input) => input.type === "email" || /user|e-?mail|login|account/.test(words(input)));

  if (name && login.username) { type(name, login.username); filled.push("username"); }
  if (login.password) for (const input of targets) { type(input, login.password); filled.push("password"); }
  if (login.code && codes.length === 1) { type(codes[0], login.code); filled.push("code"); }
  // One small field for each digit.
  if (login.code && codes.length === login.code.length) { codes.forEach((input, index) => type(input, login.code[index])); filled.push("code"); }
  return { filled };
}
