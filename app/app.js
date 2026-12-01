"use strict";

/* ============================================================================
 * PayMandate — static frontend (no build step).
 * Fill in PAYEE_REGISTRY_ADDRESS / MANDATE_PAY_ADDRESS after deployment;
 * while they are empty the page shows a "contracts not deployed yet" notice
 * and disables write actions instead of breaking.
 * ==========================================================================*/
const CONFIG = {
  RPC_URL: "https://rpc-test.qday.info",
  CHAIN_ID: 44005,
  CHAIN_ID_HEX: "0xABE5",
  CHAIN_NAME: "QDay Aevum",
  EXPLORER_URL: "https://explorer-test.qday.info",
  NATIVE_CURRENCY: { name: "tQDAY", symbol: "tQDAY", decimals: 18 },
  TUSD8_ADDRESS: "0x456569838f1d43009A91ebA4263147Afd7233483",
  TUSD8_DECIMALS: 6,
  // TODO: set after deployment (script/Deploy.s.sol on Aevum testnet)
  PAYEE_REGISTRY_ADDRESS: "0x3C993f542Dbd98A92489ae986765DcDa14cD3461",
  MANDATE_PAY_ADDRESS: "0x80F9f080575703A6d80681ad194245B4dD76E265",
};

/* Minimal human-readable ABIs — verified against src/PayeeRegistry.sol,
 * src/MandatePay.sol and the compiled artifacts in out/ (forge build).
 * Struct returns are read through the auto-generated public getters
 * invoices(uint256) / mandates(uint256), whose flat outputs are listed here. */
const PAYEE_REGISTRY_ABI = [
  "function registerPayee(string name)",
  "function renamePayee(string newName)",
  "function unregisterPayee()",
  "function resolve(string name) view returns (address)",
  "function resolveByHash(bytes32 nameHash) view returns (address)",
  "function isRegistered(address account) view returns (bool)",
  "function payeeNameOf(address account) view returns (string)",
  "function nameHashOf(string name) pure returns (bytes32)",
  "event PayeeRegistered(address indexed payee, string name, bytes32 indexed nameHash)",
  "event PayeeRenamed(address indexed payee, string oldName, string newName, bytes32 indexed newNameHash)",
  "event PayeeUnregistered(address indexed payee, string name, bytes32 indexed nameHash)",
];

const MANDATE_PAY_ABI = [
  "function createInvoice(address payee, uint256 amount, string memo) returns (uint256)",
  "function createMandate(address agent, address payee, uint256 perTxCap, uint256 totalCap, uint64 expiry) returns (uint256)",
  "function fundMandate(uint256 mandateId, uint256 amount)",
  "function agentPay(uint256 mandateId, uint256 invoiceId)",
  "function ownerPay(uint256 mandateId, uint256 invoiceId)",
  "function revokeMandate(uint256 mandateId)",
  "function withdrawEscrow(uint256 mandateId)",
  "function invoices(uint256) view returns (address payee, uint256 amount, string memo, bool paid, address paidBy, uint256 mandateId)",
  "function mandates(uint256) view returns (address owner, address agent, address payee, uint256 perTxCap, uint256 totalCap, uint256 spent, uint256 escrowBalance, uint64 expiry, bool revoked)",
  "function isMandateActive(uint256 mandateId) view returns (bool)",
  "function nextInvoiceId() view returns (uint256)",
  "function nextMandateId() view returns (uint256)",
  "function token() view returns (address)",
  "function registry() view returns (address)",
  "event InvoiceCreated(uint256 indexed invoiceId, address indexed payee, uint256 amount, string memo)",
  "event MandateCreated(uint256 indexed mandateId, address indexed owner, address indexed agent, address payee, uint256 perTxCap, uint256 totalCap, uint64 expiry)",
  "event MandateFunded(uint256 indexed mandateId, address indexed owner, uint256 amount, uint256 escrowBalance)",
  "event PaymentExecuted(uint256 indexed mandateId, uint256 indexed invoiceId, address agent, address indexed payee, uint256 amount)",
  "event MandateRevoked(uint256 indexed mandateId, address indexed owner)",
  "event EscrowWithdrawn(uint256 indexed mandateId, address indexed owner, uint256 amount)",
];

const ERC20_ABI = [
  "function approve(address spender, uint256 amount) returns (bool)",
  "function allowance(address owner, address spender) view returns (uint256)",
  "function balanceOf(address account) view returns (uint256)",
  "function decimals() view returns (uint8)",
  "function symbol() view returns (string)",
];

/* ------------------------------------------------------------------ state */
let readProvider = null;    // public RPC — read-only mode, no wallet needed
let walletProvider = null;  // MetaMask
let signer = null;
let account = null;

const deployed = Boolean(CONFIG.PAYEE_REGISTRY_ADDRESS && CONFIG.MANDATE_PAY_ADDRESS);

function $(id) { return document.getElementById(id); }
function esc(s) {
  return String(s).replace(/[&<>"']/g, (c) => ({
    "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;",
  }[c]));
}
function explorerTx(hash) { return CONFIG.EXPLORER_URL + "/tx/" + hash; }
function explorerAddr(addr) { return CONFIG.EXPLORER_URL + "/address/" + addr; }
function addrLink(addr) {
  return '<a href="' + explorerAddr(addr) + '" target="_blank" rel="noopener">' + esc(addr) + "</a>";
}
function fmtTusd8(v) { return ethers.formatUnits(v, CONFIG.TUSD8_DECIMALS) + " tUSD8"; }
function parseTusd8(str) {
  const v = ethers.parseUnits(String(str).trim(), CONFIG.TUSD8_DECIMALS);
  if (v <= 0n) throw new Error("Amount must be more than 0.");
  return v;
}
function errMsg(e) {
  if (!e) return "Unknown error";
  return e.shortMessage || e.reason || e.message || String(e);
}
function showStatus(text, isError) {
  const el = $("status");
  el.className = "notice " + (isError ? "error" : "info");
  el.textContent = text;
}
function logTx(label, hash) {
  const log = $("txLog");
  if (log.querySelector(".muted")) log.innerHTML = "";
  const li = document.createElement("li");
  li.innerHTML = esc(label) + ' — <a href="' + explorerTx(hash) + '" target="_blank" rel="noopener">' +
    esc(hash) + "</a>";
  log.prepend(li);
}
function setResult(el, html) { el.innerHTML = html; }

/* ------------------------------------------------------- contract getters */
function registryRead() {
  return new ethers.Contract(CONFIG.PAYEE_REGISTRY_ADDRESS, PAYEE_REGISTRY_ABI, readProvider);
}
function mandateRead() {
  return new ethers.Contract(CONFIG.MANDATE_PAY_ADDRESS, MANDATE_PAY_ABI, readProvider);
}
function tusd8Read() {
  return new ethers.Contract(CONFIG.TUSD8_ADDRESS, ERC20_ABI, readProvider);
}
function registryWrite() {
  return new ethers.Contract(CONFIG.PAYEE_REGISTRY_ADDRESS, PAYEE_REGISTRY_ABI, signer);
}
function mandateWrite() {
  return new ethers.Contract(CONFIG.MANDATE_PAY_ADDRESS, MANDATE_PAY_ABI, signer);
}
function tusd8Write() {
  return new ethers.Contract(CONFIG.TUSD8_ADDRESS, ERC20_ABI, signer);
}

/* Send a write tx, surface hash + explorer link immediately, wait for the
 * receipt, and return it (so callers can parse events, e.g. new IDs). */
async function sendTx(label, resultEl, txPromise) {
  const tx = await txPromise;
  const link = '<a href="' + explorerTx(tx.hash) + '" target="_blank" rel="noopener">' + esc(tx.hash) + "</a>";
  setResult(resultEl, esc(label) + " sent — tx " + link + " (waiting for confirmation…)");
  logTx(label, tx.hash);
  const receipt = await tx.wait();
  setResult(resultEl, '<span class="ok">✔ ' + esc(label) + " confirmed</span> — tx " + link +
    " (block " + receipt.blockNumber + ")");
  return receipt;
}

function requireWallet() {
  if (!signer) throw new Error("Connect your wallet first (top right).");
}
function requireDeployed() {
  if (!deployed) throw new Error("Contracts are not deployed yet — addresses are empty in CONFIG (app.js).");
}
function validAddress(v, label) {
  const a = String(v).trim();
  if (!ethers.isAddress(a)) throw new Error(label + " is not a valid address.");
  return a;
}
function validId(v, label) {
  const n = Number(String(v).trim());
  if (!Number.isInteger(n) || n < 1) throw new Error(label + " must be a positive whole number.");
  return n;
}
function guard(fn) {
  return async () => {
    try { await fn(); }
    catch (e) { showStatus(errMsg(e), true); }
  };
}

/* ---------------------------------------------------------------- wallet */
async function ensureAevumNetwork() {
  try {
    await window.ethereum.request({
      method: "wallet_switchEthereumChain",
      params: [{ chainId: CONFIG.CHAIN_ID_HEX }],
    });
  } catch (e) {
    if (e && e.code === 4902) {
      await window.ethereum.request({
        method: "wallet_addEthereumChain",
        params: [{
          chainId: CONFIG.CHAIN_ID_HEX,
          chainName: CONFIG.CHAIN_NAME,
          rpcUrls: [CONFIG.RPC_URL],
          blockExplorerUrls: [CONFIG.EXPLORER_URL],
          nativeCurrency: CONFIG.NATIVE_CURRENCY,
        }],
      });
    } else { throw e; }
  }
}

async function refreshWalletInfo() {
  if (!account) return;
  $("accountDisplay").innerHTML = "Connected: " + addrLink(account);
  try {
    const [gasBal, tokBal] = await Promise.all([
      readProvider.getBalance(account),
      tusd8Read().balanceOf(account),
    ]);
    $("balanceDisplay").textContent =
      "Balance: " + ethers.formatUnits(gasBal, 18) + " tQDAY · " + fmtTusd8(tokBal);
  } catch (_) { /* balances are best-effort */ }
  if (deployed) {
    try {
      const name = await registryRead().payeeNameOf(account);
      $("myPayeeStatus").innerHTML = name
        ? 'This wallet is registered as payee <strong>' + esc(name) + "</strong>."
        : 'This wallet has <span class="bad">no payee name</span> yet — register one above.';
    } catch (_) { /* best-effort */ }
  }
}

async function connectWallet() {
  if (!window.ethereum) {
    throw new Error("MetaMask not found. Install MetaMask, or use the read-only lookups (they work without a wallet).");
  }
  await ensureAevumNetwork();
  walletProvider = new ethers.BrowserProvider(window.ethereum);
  const net = await walletProvider.getNetwork();
  if (Number(net.chainId) !== CONFIG.CHAIN_ID) {
    throw new Error("Wallet is on chain " + net.chainId + ", not Aevum (" + CONFIG.CHAIN_ID + ").");
  }
  signer = await walletProvider.getSigner();
  account = await signer.getAddress();
  $("btnConnect").textContent = "Connected";
  showStatus("Wallet connected on QDay Aevum testnet.", false);
  await refreshWalletInfo();
}

/* -------------------------------------------------------------- registry */
async function registerPayee() {
  requireDeployed(); requireWallet();
  const name = $("regName").value.trim();
  if (!name) throw new Error("Enter a payee name first.");
  await sendTx("Register payee '" + name + "'", $("myPayeeStatus"),
    registryWrite().registerPayee(name));
  await refreshWalletInfo();
}

async function resolvePayee() {
  requireDeployed();
  const name = $("lookupName").value.trim();
  if (!name) throw new Error("Enter a name to resolve.");
  const reg = registryRead();
  const addr = await reg.resolve(name);
  if (addr === ethers.ZeroAddress) {
    setResult($("resolveResult"),
      '<span class="bad">✘ "' + esc(name) + '" is not registered</span> — do not pay this name.');
    return;
  }
  const registered = await reg.isRegistered(addr);
  setResult($("resolveResult"),
    '<span class="ok">✔ Verified payee</span><table>' +
    "<tr><td class='k'>Name</td><td>" + esc(name) + "</td></tr>" +
    "<tr><td class='k'>Address</td><td>" + addrLink(addr) + "</td></tr>" +
    "<tr><td class='k'>Registered</td><td>" + registered + "</td></tr></table>" +
    '<span class="muted">Check this address on the explorer before paying — that is Confirmation of Payee.</span>');
}

/* -------------------------------------------------------------- invoices */
function eventArg(receipt, contract, eventName, argName) {
  for (const log of receipt.logs) {
    try {
      const parsed = contract.interface.parseLog(log);
      if (parsed && parsed.name === eventName) return parsed.args[argName];
    } catch (_) { /* not our log */ }
  }
  return null;
}

async function createInvoice() {
  requireDeployed(); requireWallet();
  const payee = validAddress($("invPayee").value, "Payee address");
  const amount = parseTusd8($("invAmount").value);
  const memo = $("invMemo").value.trim();
  const contract = mandateWrite();
  const receipt = await sendTx("Create invoice", $("createInvoiceResult"),
    contract.createInvoice(payee, amount, memo));
  const id = eventArg(receipt, contract, "InvoiceCreated", "invoiceId");
  if (id !== null) {
    $("createInvoiceResult").innerHTML += "<br>Invoice ID: <strong>" + id.toString() + "</strong>" +
      ' — load it in the lookup to verify payee / amount / status.';
    $("invId").value = id.toString();
  }
}

async function lookupInvoice() {
  requireDeployed();
  const id = validId($("invId").value, "Invoice ID");
  const mp0 = mandateRead();
  if (BigInt(id) >= await mp0.nextInvoiceId()) throw new Error("Invoice #" + id + " does not exist yet.");
  const inv = await mp0.invoices(id);
  let payeeName = "";
  try { payeeName = await registryRead().payeeNameOf(inv.payee); } catch (_) { /* optional */ }
  setResult($("invoiceResult"),
    "<table>" +
    "<tr><td class='k'>Payee</td><td>" + addrLink(inv.payee) +
      (payeeName ? " (" + esc(payeeName) + ")" : "") + "</td></tr>" +
    "<tr><td class='k'>Amount</td><td>" + fmtTusd8(inv.amount) + "</td></tr>" +
    "<tr><td class='k'>Memo</td><td>" + esc(inv.memo || "—") + "</td></tr>" +
    "<tr><td class='k'>Status</td><td>" + (inv.paid
      ? '<span class="ok">PAID</span> by ' + addrLink(inv.paidBy) + " via mandate #" + inv.mandateId.toString()
      : '<span class="bad">UNPAID</span>') + "</td></tr></table>");
}

/* -------------------------------------------------------------- mandates */
async function createMandate() {
  requireDeployed(); requireWallet();
  const agent = validAddress($("manAgent").value, "Agent address");
  const payee = validAddress($("manPayee").value, "Payee address");
  const perTxCap = parseTusd8($("manPerTx").value);
  const totalCap = parseTusd8($("manTotal").value);
  const days = Number($("manExpiryDays").value);
  if (!Number.isFinite(days) || days < 0) throw new Error("Expiry days must be 0 or more.");
  const expiry = days > 0 ? BigInt(Math.floor(Date.now() / 1000) + Math.floor(days) * 86400) : 0n;
  const contract = mandateWrite();
  const receipt = await sendTx("Create mandate", $("createMandateResult"),
    contract.createMandate(agent, payee, perTxCap, totalCap, expiry));
  const id = eventArg(receipt, contract, "MandateCreated", "mandateId");
  if (id !== null) {
    $("createMandateResult").innerHTML += "<br>Mandate ID: <strong>" + id.toString() + "</strong>" +
      " — fund its escrow next (panel on the right).";
    $("fundMandateId").value = id.toString();
    $("manId").value = id.toString();
  }
}

async function fundMandate() {
  requireDeployed(); requireWallet();
  const id = validId($("fundMandateId").value, "Mandate ID");
  const amount = parseTusd8($("fundAmount").value);
  const token = tusd8Write();
  const allowance = await token.allowance(account, CONFIG.MANDATE_PAY_ADDRESS);
  if (allowance < amount) {
    await sendTx("Approve tUSD8 for MandatePay", $("fundResult"),
      token.approve(CONFIG.MANDATE_PAY_ADDRESS, amount));
  }
  await sendTx("Fund mandate #" + id + " escrow", $("fundResult"),
    mandateWrite().fundMandate(id, amount));
  await refreshWalletInfo();
}

async function lookupMandate() {
  requireDeployed();
  const id = validId($("manId").value, "Mandate ID");
  const mp = mandateRead();
  if (BigInt(id) >= await mp.nextMandateId()) throw new Error("Mandate #" + id + " does not exist yet.");
  const m = await mp.mandates(id);
  const active = await mp.isMandateActive(id);
  let payeeName = "";
  try { payeeName = await registryRead().payeeNameOf(m.payee); } catch (_) { /* optional */ }
  const expiryText = m.expiry === 0n
    ? "no expiry"
    : new Date(Number(m.expiry) * 1000).toLocaleString() + " (unix " + m.expiry.toString() + ")";
  setResult($("mandateResult"),
    "<table>" +
    "<tr><td class='k'>Owner</td><td>" + addrLink(m.owner) + "</td></tr>" +
    "<tr><td class='k'>Agent</td><td>" + addrLink(m.agent) + "</td></tr>" +
    "<tr><td class='k'>Payee</td><td>" + addrLink(m.payee) +
      (payeeName ? " (" + esc(payeeName) + ")" : "") + "</td></tr>" +
    "<tr><td class='k'>Per-tx cap</td><td>" + fmtTusd8(m.perTxCap) + "</td></tr>" +
    "<tr><td class='k'>Total cap</td><td>" + fmtTusd8(m.totalCap) + "</td></tr>" +
    "<tr><td class='k'>Spent</td><td>" + fmtTusd8(m.spent) + "</td></tr>" +
    "<tr><td class='k'>Escrow</td><td>" + fmtTusd8(m.escrowBalance) + "</td></tr>" +
    "<tr><td class='k'>Expiry</td><td>" + esc(expiryText) + "</td></tr>" +
    "<tr><td class='k'>Revoked</td><td>" + m.revoked + "</td></tr>" +
    "<tr><td class='k'>Active now</td><td>" + (active
      ? '<span class="ok">yes</span>' : '<span class="bad">no</span>') + "</td></tr></table>");
}

/* ------------------------------------------------------------------ pay */
async function agentPay() {
  requireDeployed(); requireWallet();
  const mid = validId($("payMandateId").value, "Mandate ID");
  const iid = validId($("payInvoiceId").value, "Invoice ID");
  await sendTx("Agent pay invoice #" + iid + " via mandate #" + mid, $("payResult"),
    mandateWrite().agentPay(mid, iid));
  await refreshWalletInfo();
}

async function ownerPay() {
  requireDeployed(); requireWallet();
  const mid = validId($("payMandateId").value, "Mandate ID");
  const iid = validId($("payInvoiceId").value, "Invoice ID");
  await sendTx("Owner pay invoice #" + iid + " via mandate #" + mid, $("payResult"),
    mandateWrite().ownerPay(mid, iid));
  await refreshWalletInfo();
}

async function revokeMandate() {
  requireDeployed(); requireWallet();
  const mid = validId($("payMandateId").value, "Mandate ID");
  await sendTx("Revoke mandate #" + mid, $("payResult"),
    mandateWrite().revokeMandate(mid));
}

async function withdrawEscrow() {
  requireDeployed(); requireWallet();
  const mid = validId($("payMandateId").value, "Mandate ID");
  await sendTx("Withdraw escrow of mandate #" + mid, $("payResult"),
    mandateWrite().withdrawEscrow(mid));
  await refreshWalletInfo();
}

/* ------------------------------------------------------------------ init */
function init() {
  if (typeof ethers === "undefined") {
    const el = $("fatalError");
    el.classList.remove("hidden");
    el.textContent = "ethers.js failed to load from the CDN — check your internet connection and reload. " +
      "No action on this page can run without it.";
    document.querySelectorAll("button").forEach((b) => { b.disabled = true; });
    return;
  }
  readProvider = new ethers.JsonRpcProvider(CONFIG.RPC_URL);
  if (!deployed) {
    $("deployNotice").classList.remove("hidden");
    ["btnRegister", "btnCreateInvoice", "btnCreateMandate", "btnFund",
     "btnAgentPay", "btnOwnerPay", "btnRevoke", "btnWithdraw",
     "btnResolve", "btnInvoiceLookup", "btnMandateLookup",
    ].forEach((id) => { $(id).disabled = true; });
  }
  $("btnConnect").addEventListener("click", guard(connectWallet));
  $("btnRegister").addEventListener("click", guard(registerPayee));
  $("btnResolve").addEventListener("click", guard(resolvePayee));
  $("btnCreateInvoice").addEventListener("click", guard(createInvoice));
  $("btnInvoiceLookup").addEventListener("click", guard(lookupInvoice));
  $("btnCreateMandate").addEventListener("click", guard(createMandate));
  $("btnFund").addEventListener("click", guard(fundMandate));
  $("btnMandateLookup").addEventListener("click", guard(lookupMandate));
  $("btnAgentPay").addEventListener("click", guard(agentPay));
  $("btnOwnerPay").addEventListener("click", guard(ownerPay));
  $("btnRevoke").addEventListener("click", guard(revokeMandate));
  $("btnWithdraw").addEventListener("click", guard(withdrawEscrow));
  if (window.ethereum && window.ethereum.on) {
    window.ethereum.on("accountsChanged", () => { window.location.reload(); });
    window.ethereum.on("chainChanged", () => { window.location.reload(); });
  }
}

document.addEventListener("DOMContentLoaded", init);
