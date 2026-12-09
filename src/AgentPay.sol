// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

/// @title AgentPay — x402-style agent payment flow for the Aevum Builder Challenge #1
/// @notice A principal opens a *scoped session* for one AI agent and one merchant:
///  the session carries a tUSD8 budget, a per-transaction cap and an expiry.
///  The merchant issues invoices (x402-style payment requests) and the agent
///  settles them from the session escrow. Every state change emits an event,
///  so the full audit trail — and every verifiable receipt — is on-chain.
/// @dev Stablecoin: tUSD8, an ERC-20 with 6 decimals, on the QDay Aevum
///  Testnet (chain 44005) at 0x456569838f1d43009A91ebA4263147Afd7233483.
///  The token address is an immutable constructor argument so tests can
///  substitute a mock; deploy on testnet with the real address.
///  Safety: ReentrancyGuard on every token-moving function, SafeERC20,
///  checks-effects-interactions, least-privilege roles (principal / agent /
///  merchant / owner are distinct), and Pausable for emergency stops.
contract AgentPay is ReentrancyGuard, Pausable, Ownable {
    using SafeERC20 for IERC20;

    // ------------------------------------------------------------------------
    // Types
    // ------------------------------------------------------------------------

    /// @notice A scoped payment session: one agent, one merchant, one budget.
    struct Session {
        address principal; // funds the session, may revoke / top up
        address agent; // settles invoices (the AI assistant)
        address merchant; // issues invoices, receives payment
        uint256 budget; // total tUSD8 escrowed (grows with top-ups)
        uint256 spent; // tUSD8 paid out so far
        uint256 perTxCap; // max amount of any single invoice
        uint256 expiresAt; // unix timestamp after which no new activity
        bool revoked; // true once revoked by the principal
    }

    /// @notice An x402-style payment request issued by the merchant.
    struct Invoice {
        bytes32 id; // merchant-chosen, unique per session
        uint256 sessionId;
        address merchant;
        uint256 amount; // tUSD8, 6 decimals
        bool paid; // false until settled exactly once
        uint256 createdAt;
    }

    // ------------------------------------------------------------------------
    // State
    // ------------------------------------------------------------------------

    /// @notice The tUSD8 stablecoin (immutable: fixed at deployment).
    IERC20 public immutable token;

    /// @notice Next session id (sessions are numbered from 0).
    uint256 public nextSessionId;

    mapping(uint256 => Session) private _sessions;
    mapping(uint256 => mapping(bytes32 => Invoice)) private _invoices;
    /// @notice invoiceExists[sessionId][invoiceId] — separate flag because a
    /// stored Invoice with amount 0 is indistinguishable from "never created".
    mapping(uint256 => mapping(bytes32 => bool)) private _invoiceExists;

    // ------------------------------------------------------------------------
    // Events — the on-chain audit trail; PaymentSettled is the receipt.
    // ------------------------------------------------------------------------

    event SessionCreated(
        uint256 indexed sessionId,
        address indexed principal,
        address indexed agent,
        address merchant,
        uint256 budget,
        uint256 perTxCap,
        uint256 expiresAt
    );
    event InvoiceCreated(
        uint256 indexed sessionId,
        bytes32 indexed invoiceId,
        address indexed merchant,
        uint256 amount
    );
    /// @notice Verifiable receipt: emitted exactly once per invoice, on settle.
    event PaymentSettled(
        uint256 indexed sessionId,
        bytes32 indexed invoiceId,
        address indexed merchant,
        uint256 amount,
        uint256 timestamp
    );
    event SessionRevoked(uint256 indexed sessionId, address indexed principal, uint256 refunded);
    event SessionRefunded(uint256 indexed sessionId, address indexed principal, uint256 refunded);
    event SessionToppedUp(uint256 indexed sessionId, uint256 amount, uint256 newBudget);

    // ------------------------------------------------------------------------
    // Errors — cheaper and clearer than revert strings.
    // ------------------------------------------------------------------------

    error ZeroBudget();
    error ZeroPerTxCap();
    error PerTxCapExceedsBudget();
    error ZeroDuration();
    error ZeroAgent();
    error ZeroMerchant();
    error SessionNotFound();
    error SessionExpired();
    error SessionRevokedError();
    error NotMerchant();
    error NotAgent();
    error NotPrincipal();
    error ZeroAmount();
    error AmountExceedsCap();
    error DuplicateInvoice();
    error InvoiceNotFound();
    error InvoiceAlreadyPaid();
    error BudgetExceeded();
    error SessionNotExpired();
    error AlreadyRevoked();

    // ------------------------------------------------------------------------
    // Constructor
    // ------------------------------------------------------------------------

    /// @param token_ Address of the tUSD8 ERC-20 (6 decimals).
    constructor(address token_) Ownable(msg.sender) {
        require(token_ != address(0), "AgentPay: zero token address");
        token = IERC20(token_);
    }

    // ------------------------------------------------------------------------
    // Sessions
    // ------------------------------------------------------------------------

    /// @notice Open a scoped session. Pulls `budget` tUSD8 from the caller
    ///  (the principal), who must approve this contract first.
    /// @param agent The AI assistant allowed to settle invoices.
    /// @param merchant The only payee / invoice issuer for this session.
    /// @param budget Total tUSD8 escrowed for the session.
    /// @param perTxCap Maximum amount of any single invoice (<= budget).
    /// @param durationSeconds Lifetime of the session from now.
    /// @return sessionId The id of the newly created session.
    function createSession(
        address agent,
        address merchant,
        uint256 budget,
        uint256 perTxCap,
        uint256 durationSeconds
    ) external nonReentrant whenNotPaused returns (uint256 sessionId) {
        if (budget == 0) revert ZeroBudget();
        if (perTxCap == 0) revert ZeroPerTxCap();
        if (perTxCap > budget) revert PerTxCapExceedsBudget();
        if (durationSeconds == 0) revert ZeroDuration();
        if (agent == address(0)) revert ZeroAgent();
        if (merchant == address(0)) revert ZeroMerchant();

        sessionId = nextSessionId++;
        uint256 expiresAt = block.timestamp + durationSeconds;

        _sessions[sessionId] = Session({
            principal: msg.sender,
            agent: agent,
            merchant: merchant,
            budget: budget,
            spent: 0,
            perTxCap: perTxCap,
            expiresAt: expiresAt,
            revoked: false
        });

        // Effects recorded before the external token call.
        token.safeTransferFrom(msg.sender, address(this), budget);

        emit SessionCreated(sessionId, msg.sender, agent, merchant, budget, perTxCap, expiresAt);
    }

    /// @notice Add funds to a live session. Only the principal.
    function topUp(uint256 sessionId, uint256 amount)
        external
        nonReentrant
        whenNotPaused
    {
        Session storage session = _sessions[sessionId];
        if (session.principal == address(0)) revert SessionNotFound();
        if (msg.sender != session.principal) revert NotPrincipal();
        if (session.revoked) revert SessionRevokedError();
        if (block.timestamp >= session.expiresAt) revert SessionExpired();
        if (amount == 0) revert ZeroAmount();

        session.budget += amount;
        token.safeTransferFrom(msg.sender, address(this), amount);

        emit SessionToppedUp(sessionId, amount, session.budget);
    }

    /// @notice Revoke a session and refund the unspent remainder to the
    ///  principal. Only the principal. Revocation is final.
    function revokeSession(uint256 sessionId) external nonReentrant {
        Session storage session = _sessions[sessionId];
        if (session.principal == address(0)) revert SessionNotFound();
        if (msg.sender != session.principal) revert NotPrincipal();
        if (session.revoked) revert AlreadyRevoked();

        uint256 refund = session.budget - session.spent;
        session.revoked = true; // effect before the external call

        if (refund > 0) {
            token.safeTransfer(session.principal, refund);
        }

        emit SessionRevoked(sessionId, msg.sender, refund);
    }

    /// @notice Refund the unspent remainder of an *expired* session to its
    ///  principal. Anyone may call it (e.g. a keeper / the agent itself).
    function refundExpired(uint256 sessionId) external nonReentrant {
        Session storage session = _sessions[sessionId];
        if (session.principal == address(0)) revert SessionNotFound();
        if (session.revoked) revert AlreadyRevoked();
        if (block.timestamp < session.expiresAt) revert SessionNotExpired();

        uint256 refund = session.budget - session.spent;
        session.revoked = true; // marks the session closed; no second refund

        if (refund > 0) {
            token.safeTransfer(session.principal, refund);
        }

        emit SessionRefunded(sessionId, session.principal, refund);
    }

    // ------------------------------------------------------------------------
    // Invoices (x402-style payment requests) and settlement
    // ------------------------------------------------------------------------

    /// @notice Issue an invoice against a session. Only the session's merchant.
    ///  The invoice id must be unique within the session; the amount must fit
    ///  the session's per-transaction cap.
    function createInvoice(uint256 sessionId, bytes32 invoiceId, uint256 amount)
        external
        whenNotPaused
    {
        Session storage session = _sessions[sessionId];
        if (session.principal == address(0)) revert SessionNotFound();
        if (msg.sender != session.merchant) revert NotMerchant();
        if (session.revoked) revert SessionRevokedError();
        if (block.timestamp >= session.expiresAt) revert SessionExpired();
        if (amount == 0) revert ZeroAmount();
        if (amount > session.perTxCap) revert AmountExceedsCap();
        if (_invoiceExists[sessionId][invoiceId]) revert DuplicateInvoice();

        _invoiceExists[sessionId][invoiceId] = true;
        _invoices[sessionId][invoiceId] = Invoice({
            id: invoiceId,
            sessionId: sessionId,
            merchant: msg.sender,
            amount: amount,
            paid: false,
            createdAt: block.timestamp
        });

        emit InvoiceCreated(sessionId, invoiceId, msg.sender, amount);
    }

    /// @notice Settle an invoice: pay the merchant from the session escrow.
    ///  Only the session's agent. Idempotency core: `paid` is flipped before
    ///  the transfer, so an invoice can never be settled twice — a retry of
    ///  the same settle call reverts with InvoiceAlreadyPaid instead of
    ///  double-paying.
    function settleInvoice(uint256 sessionId, bytes32 invoiceId)
        external
        nonReentrant
        whenNotPaused
    {
        Session storage session = _sessions[sessionId];
        if (session.principal == address(0)) revert SessionNotFound();
        if (msg.sender != session.agent) revert NotAgent();
        if (session.revoked) revert SessionRevokedError();
        if (block.timestamp >= session.expiresAt) revert SessionExpired();
        if (!_invoiceExists[sessionId][invoiceId]) revert InvoiceNotFound();

        Invoice storage invoice = _invoices[sessionId][invoiceId];
        if (invoice.paid) revert InvoiceAlreadyPaid();
        if (session.spent + invoice.amount > session.budget) revert BudgetExceeded();

        // Effects first, then the external call (checks-effects-interactions).
        invoice.paid = true;
        session.spent += invoice.amount;

        token.safeTransfer(session.merchant, invoice.amount);

        emit PaymentSettled(
            sessionId, invoiceId, session.merchant, invoice.amount, block.timestamp
        );
    }

    // ------------------------------------------------------------------------
    // Emergency controls (owner only)
    // ------------------------------------------------------------------------

    function pause() external onlyOwner {
        _pause();
    }

    function unpause() external onlyOwner {
        _unpause();
    }

    // ------------------------------------------------------------------------
    // Views
    // ------------------------------------------------------------------------

    function getSession(uint256 sessionId) external view returns (Session memory) {
        if (_sessions[sessionId].principal == address(0)) revert SessionNotFound();
        return _sessions[sessionId];
    }

    function getInvoice(uint256 sessionId, bytes32 invoiceId)
        external
        view
        returns (Invoice memory)
    {
        if (!_invoiceExists[sessionId][invoiceId]) revert InvoiceNotFound();
        return _invoices[sessionId][invoiceId];
    }

    /// @notice True if an invoice id has already been used in this session.
    function invoiceExists(uint256 sessionId, bytes32 invoiceId) external view returns (bool) {
        return _invoiceExists[sessionId][invoiceId];
    }

    /// @notice Unspent budget of a session (budget - spent).
    function remainingBudget(uint256 sessionId) external view returns (uint256) {
        Session storage session = _sessions[sessionId];
        if (session.principal == address(0)) revert SessionNotFound();
        return session.budget - session.spent;
    }

    /// @notice A session is active when it exists, is not revoked and has not
    ///  expired. (Paused state is a contract-level emergency stop and is
    ///  reported separately via `paused()`.)
    function isActive(uint256 sessionId) external view returns (bool) {
        Session storage session = _sessions[sessionId];
        if (session.principal == address(0)) return false;
        return !session.revoked && block.timestamp < session.expiresAt;
    }
}
