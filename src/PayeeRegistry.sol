// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title PayeeRegistry
/// @notice ERC-8004-shaped payee identity registry (Confirmation of Payee).
///         Each address binds itself to one unique human-readable name; a name
///         maps to exactly one address. There is no admin: every payee manages
///         only its own name. Designed to be migration-ready for QDay's
///         official ERC-8004 registry when it opens (it is not public yet).
contract PayeeRegistry {
    // ------------------------------------------------------------------ events
    event PayeeRegistered(address indexed payee, string name, bytes32 indexed nameHash);
    event PayeeRenamed(address indexed payee, string oldName, string newName, bytes32 indexed newNameHash);
    event PayeeUnregistered(address indexed payee, string name, bytes32 indexed nameHash);

    // ------------------------------------------------------------------ errors
    error EmptyName();
    error NameTooLong();
    error NameTaken(string name);
    error AlreadyRegistered();
    error NotRegistered();

    // ------------------------------------------------------------------ state
    uint256 public constant MAX_NAME_LENGTH = 64;

    /// @notice name hash -> payee address (address(0) = free)
    mapping(bytes32 => address) private _addressByNameHash;
    /// @notice payee address -> name hash (bytes32(0) = unregistered)
    mapping(address => bytes32) private _nameHashByAddress;
    /// @notice payee address -> display name (kept for payeeNameOf / UIs)
    mapping(address => string) private _nameByAddress;

    // -------------------------------------------------------------- register
    /// @notice Bind msg.sender to `name`. The name must be free and msg.sender
    ///         must not already hold a name (use renamePayee to change it).
    function registerPayee(string calldata name) external {
        bytes32 nameHash = _validateAndHash(name);
        if (_nameHashByAddress[msg.sender] != bytes32(0)) revert AlreadyRegistered();
        if (_addressByNameHash[nameHash] != address(0)) revert NameTaken(name);

        _addressByNameHash[nameHash] = msg.sender;
        _nameHashByAddress[msg.sender] = nameHash;
        _nameByAddress[msg.sender] = name;

        emit PayeeRegistered(msg.sender, name, nameHash);
    }

    /// @notice Change msg.sender's name to a new, free name. The old name is
    ///         released immediately and can be claimed by someone else.
    function renamePayee(string calldata newName) external {
        bytes32 oldHash = _nameHashByAddress[msg.sender];
        if (oldHash == bytes32(0)) revert NotRegistered();

        bytes32 newHash = _validateAndHash(newName);
        if (newHash == oldHash) return; // no-op rename to the same name
        if (_addressByNameHash[newHash] != address(0)) revert NameTaken(newName);

        string memory oldName = _nameByAddress[msg.sender];
        delete _addressByNameHash[oldHash];
        _addressByNameHash[newHash] = msg.sender;
        _nameHashByAddress[msg.sender] = newHash;
        _nameByAddress[msg.sender] = newName;

        emit PayeeRenamed(msg.sender, oldName, newName, newHash);
    }

    /// @notice Release msg.sender's name entirely.
    function unregisterPayee() external {
        bytes32 nameHash = _nameHashByAddress[msg.sender];
        if (nameHash == bytes32(0)) revert NotRegistered();

        string memory name = _nameByAddress[msg.sender];
        delete _addressByNameHash[nameHash];
        delete _nameHashByAddress[msg.sender];
        delete _nameByAddress[msg.sender];

        emit PayeeUnregistered(msg.sender, name, nameHash);
    }

    // ------------------------------------------------------------------ views
    /// @notice Resolve a payee name to its address. Returns address(0) if free.
    function resolve(string calldata name) external view returns (address) {
        return _addressByNameHash[keccak256(bytes(name))];
    }

    /// @notice Resolve a name hash to its address. Returns address(0) if free.
    function resolveByHash(bytes32 nameHash) external view returns (address) {
        return _addressByNameHash[nameHash];
    }

    /// @notice True if `account` currently holds a name.
    function isRegistered(address account) external view returns (bool) {
        return _nameHashByAddress[account] != bytes32(0);
    }

    /// @notice The name bound to `account` ("" if unregistered).
    function payeeNameOf(address account) external view returns (string memory) {
        return _nameByAddress[account];
    }

    /// @notice Canonical hash of a name (keccak256 of its raw bytes).
    function nameHashOf(string calldata name) external pure returns (bytes32) {
        return keccak256(bytes(name));
    }

    // ---------------------------------------------------------------- internal
    function _validateAndHash(string calldata name) internal pure returns (bytes32) {
        uint256 len = bytes(name).length;
        if (len == 0) revert EmptyName();
        if (len > MAX_NAME_LENGTH) revert NameTooLong();
        return keccak256(bytes(name));
    }
}
