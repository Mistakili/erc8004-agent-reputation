// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {ERC721URIStorage, ERC721} from "@openzeppelin/contracts/token/ERC721/extensions/ERC721URIStorage.sol";
import {EIP712} from "@openzeppelin/contracts/utils/cryptography/EIP712.sol";
import {SignatureChecker} from "@openzeppelin/contracts/utils/cryptography/SignatureChecker.sol";

/// @title ERC-8004 Identity Registry — reference implementation
/// @notice Per-chain singleton mapping AI agents to ERC-721 NFTs whose tokenURI
///         resolves to a registration JSON file (the agent's "business card").
/// @dev Implements the DRAFT spec retrieved from https://eips.ethereum.org/EIPS/eip-8004
///      on 2026-04-23. Submitted to Mantle Turing Test Hackathon 2026.
contract IdentityRegistry is ERC721URIStorage, EIP712 {
    string private constant _AGENT_WALLET_KEY = "agentWallet";
    bytes32 private constant _AGENT_WALLET_KEY_HASH = keccak256(bytes(_AGENT_WALLET_KEY));

    bytes32 private constant SET_AGENT_WALLET_TYPEHASH =
        keccak256("SetAgentWallet(uint256 agentId,address newWallet,uint256 deadline)");

    struct MetadataEntry {
        string metadataKey;
        bytes metadataValue;
    }

    uint256 private _nextAgentId = 1;

    mapping(uint256 agentId => mapping(string metadataKey => bytes value)) private _metadata;
    mapping(uint256 agentId => address wallet) private _agentWallets;
    mapping(uint256 agentId => mapping(address wallet => uint256 nonce)) private _walletNonces;

    event Registered(uint256 indexed agentId, string agentURI, address indexed owner);
    event URIUpdated(uint256 indexed agentId, string newURI, address indexed updatedBy);
    event MetadataSet(
        uint256 indexed agentId,
        string indexed indexedMetadataKey,
        string metadataKey,
        bytes metadataValue
    );

    error AgentNotFound(uint256 agentId);
    error NotOwnerOrOperator(uint256 agentId, address caller);
    error UseSetAgentWallet();
    error SignatureExpired(uint256 deadline);
    error InvalidWalletSignature();

    constructor() ERC721("ERC-8004 Agent", "AGENT") EIP712("ERC-8004 IdentityRegistry", "1") {}

    // -----------------------------------------------------------------------
    // Registration
    // -----------------------------------------------------------------------

    function register(string calldata agentURI, MetadataEntry[] calldata metadata)
        external
        returns (uint256 agentId)
    {
        agentId = _mintAgent(agentURI);
        for (uint256 i = 0; i < metadata.length; i++) {
            _writeMetadata(agentId, metadata[i].metadataKey, metadata[i].metadataValue);
        }
    }

    function register(string calldata agentURI) external returns (uint256 agentId) {
        agentId = _mintAgent(agentURI);
    }

    function register() external returns (uint256 agentId) {
        agentId = _mintAgent("");
    }

    function _mintAgent(string memory agentURI) internal returns (uint256 agentId) {
        agentId = _nextAgentId++;
        _safeMint(msg.sender, agentId);
        if (bytes(agentURI).length > 0) {
            _setTokenURI(agentId, agentURI);
        }
        emit Registered(agentId, agentURI, msg.sender);
    }

    // -----------------------------------------------------------------------
    // URI management
    // -----------------------------------------------------------------------

    function setAgentURI(uint256 agentId, string calldata newURI) external {
        _requireOwnerOrOperator(agentId);
        _setTokenURI(agentId, newURI);
        emit URIUpdated(agentId, newURI, msg.sender);
    }

    // -----------------------------------------------------------------------
    // Generic metadata
    // -----------------------------------------------------------------------

    function setMetadata(uint256 agentId, string calldata metadataKey, bytes calldata metadataValue) external {
        _requireOwnerOrOperator(agentId);
        if (keccak256(bytes(metadataKey)) == _AGENT_WALLET_KEY_HASH) revert UseSetAgentWallet();
        _writeMetadata(agentId, metadataKey, metadataValue);
    }

    function _writeMetadata(uint256 agentId, string memory metadataKey, bytes memory metadataValue) internal {
        _metadata[agentId][metadataKey] = metadataValue;
        emit MetadataSet(agentId, metadataKey, metadataKey, metadataValue);
    }

    function getMetadata(uint256 agentId, string memory metadataKey) external view returns (bytes memory) {
        if (keccak256(bytes(metadataKey)) == _AGENT_WALLET_KEY_HASH) {
            address w = _agentWallets[agentId];
            if (w == address(0)) return bytes("");
            return abi.encode(w);
        }
        return _metadata[agentId][metadataKey];
    }

    // -----------------------------------------------------------------------
    // agentWallet — reserved key, EIP-712 + ERC-1271 gated
    // -----------------------------------------------------------------------

    function setAgentWallet(uint256 agentId, address newWallet, uint256 deadline, bytes calldata signature) external {
        _requireAgentExists(agentId);
        if (block.timestamp > deadline) revert SignatureExpired(deadline);

        uint256 nonce = _walletNonces[agentId][newWallet]++;
        bytes32 structHash = keccak256(
            abi.encode(SET_AGENT_WALLET_TYPEHASH, agentId, newWallet, deadline, nonce)
        );
        bytes32 digest = _hashTypedDataV4(structHash);

        if (!SignatureChecker.isValidSignatureNow(newWallet, digest, signature)) {
            revert InvalidWalletSignature();
        }

        _agentWallets[agentId] = newWallet;
        emit MetadataSet(agentId, _AGENT_WALLET_KEY, _AGENT_WALLET_KEY, abi.encode(newWallet));
    }

    function getAgentWallet(uint256 agentId) external view returns (address) {
        return _agentWallets[agentId];
    }

    function unsetAgentWallet(uint256 agentId) external {
        _requireOwnerOrOperator(agentId);
        delete _agentWallets[agentId];
        emit MetadataSet(agentId, _AGENT_WALLET_KEY, _AGENT_WALLET_KEY, bytes(""));
    }

    function walletNonce(uint256 agentId, address wallet) external view returns (uint256) {
        return _walletNonces[agentId][wallet];
    }

    // -----------------------------------------------------------------------
    // Introspection helpers
    // -----------------------------------------------------------------------

    function nextAgentId() external view returns (uint256) {
        return _nextAgentId;
    }

    // -----------------------------------------------------------------------
    // Internal access control
    // -----------------------------------------------------------------------

    function _requireAgentExists(uint256 agentId) internal view {
        if (_ownerOf(agentId) == address(0)) revert AgentNotFound(agentId);
    }

    function _requireOwnerOrOperator(uint256 agentId) internal view {
        address owner = _ownerOf(agentId);
        if (owner == address(0)) revert AgentNotFound(agentId);
        if (!_isAuthorized(owner, msg.sender, agentId)) {
            revert NotOwnerOrOperator(agentId, msg.sender);
        }
    }
}
