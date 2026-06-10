// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";

/// @title ERC-8004 Reputation Registry — reference implementation
/// @notice Append-only feedback log for ERC-8004 agents. Stores feedback values,
///         tags and revoke flags on-chain; full feedback JSON lives off-chain
///         and is bound to the entry via the `feedbackHash` emitted in events.
/// @dev Implements the DRAFT spec retrieved from https://eips.ethereum.org/EIPS/eip-8004
///      on 2026-04-23. Submitted to Mantle Turing Test Hackathon 2026.
///
/// Critical spec constraints enforced:
///   - `giveFeedback` MUST NOT be called by the agent's owner or operator.
///   - `getSummary` MUST receive a non-empty client list (Sybil protection).
///   - `feedbackIndex` is 1-based per (agent, client) pair.
contract ReputationRegistry {
    struct Feedback {
        int128 value;
        uint8 valueDecimals;
        string tag1;
        string tag2;
        bool isRevoked;
    }

    bool private _initialized;
    IERC721 private _identityRegistry;

    // agentId => clientAddress => feedbackIndex (1-based) => Feedback
    mapping(uint256 => mapping(address => mapping(uint64 => Feedback))) private _feedback;
    // agentId => clientAddress => last (highest) feedbackIndex written
    mapping(uint256 => mapping(address => uint64)) private _lastIndex;
    // agentId => list of clients that have ever submitted feedback
    mapping(uint256 => address[]) private _clients;
    mapping(uint256 => mapping(address => bool)) private _isClient;

    // agentId => clientAddress => feedbackIndex => responder => count
    mapping(uint256 => mapping(address => mapping(uint64 => mapping(address => uint64))))
        private _responseCount;

    event Initialized(address indexed identityRegistry);
    event NewFeedback(
        uint256 indexed agentId,
        address indexed clientAddress,
        uint64 feedbackIndex,
        int128 value,
        uint8 valueDecimals,
        string indexed indexedTag1,
        string tag1,
        string tag2,
        string endpoint,
        string feedbackURI,
        bytes32 feedbackHash
    );
    event FeedbackRevoked(
        uint256 indexed agentId,
        address indexed clientAddress,
        uint64 indexed feedbackIndex
    );
    event ResponseAppended(
        uint256 indexed agentId,
        address indexed clientAddress,
        uint64 feedbackIndex,
        address indexed responder,
        string responseURI,
        bytes32 responseHash
    );

    error AlreadyInitialized();
    error NotInitialized();
    error AgentNotFound(uint256 agentId);
    error SubmitterIsOwnerOrOperator(uint256 agentId, address submitter);
    error InvalidValueDecimals(uint8 valueDecimals);
    error EmptyClientList();
    error FeedbackNotFound(uint256 agentId, address client, uint64 feedbackIndex);

    function initialize(address identityRegistry_) external {
        if (_initialized) revert AlreadyInitialized();
        _initialized = true;
        _identityRegistry = IERC721(identityRegistry_);
        emit Initialized(identityRegistry_);
    }

    function getIdentityRegistry() external view returns (address) {
        return address(_identityRegistry);
    }

    // -----------------------------------------------------------------------
    // Core: post / revoke / respond
    // -----------------------------------------------------------------------

    function giveFeedback(
        uint256 agentId,
        int128 value,
        uint8 valueDecimals,
        string calldata tag1,
        string calldata tag2,
        string calldata endpoint,
        string calldata feedbackURI,
        bytes32 feedbackHash
    ) external {
        if (!_initialized) revert NotInitialized();
        if (valueDecimals > 18) revert InvalidValueDecimals(valueDecimals);

        // Spec: submitter MUST NOT be the agent's owner or operator
        address owner = _safeOwnerOf(agentId);
        if (msg.sender == owner || _identityRegistry.isApprovedForAll(owner, msg.sender)) {
            revert SubmitterIsOwnerOrOperator(agentId, msg.sender);
        }

        uint64 newIndex = _lastIndex[agentId][msg.sender] + 1;
        _lastIndex[agentId][msg.sender] = newIndex;

        _feedback[agentId][msg.sender][newIndex] = Feedback({
            value: value,
            valueDecimals: valueDecimals,
            tag1: tag1,
            tag2: tag2,
            isRevoked: false
        });

        if (!_isClient[agentId][msg.sender]) {
            _isClient[agentId][msg.sender] = true;
            _clients[agentId].push(msg.sender);
        }

        emit NewFeedback(
            agentId,
            msg.sender,
            newIndex,
            value,
            valueDecimals,
            tag1,
            tag1,
            tag2,
            endpoint,
            feedbackURI,
            feedbackHash
        );
    }

    function revokeFeedback(uint256 agentId, uint64 feedbackIndex) external {
        Feedback storage fb = _feedback[agentId][msg.sender][feedbackIndex];
        if (feedbackIndex == 0 || feedbackIndex > _lastIndex[agentId][msg.sender]) {
            revert FeedbackNotFound(agentId, msg.sender, feedbackIndex);
        }
        fb.isRevoked = true;
        emit FeedbackRevoked(agentId, msg.sender, feedbackIndex);
    }

    function appendResponse(
        uint256 agentId,
        address clientAddress,
        uint64 feedbackIndex,
        string calldata responseURI,
        bytes32 responseHash
    ) external {
        if (feedbackIndex == 0 || feedbackIndex > _lastIndex[agentId][clientAddress]) {
            revert FeedbackNotFound(agentId, clientAddress, feedbackIndex);
        }
        _responseCount[agentId][clientAddress][feedbackIndex][msg.sender]++;
        emit ResponseAppended(agentId, clientAddress, feedbackIndex, msg.sender, responseURI, responseHash);
    }

    // -----------------------------------------------------------------------
    // Reads
    // -----------------------------------------------------------------------

    function getSummary(
        uint256 agentId,
        address[] calldata clientAddresses,
        string calldata tag1,
        string calldata tag2
    ) external view returns (uint64 count, int128 summaryValue, uint8 summaryValueDecimals) {
        if (clientAddresses.length == 0) revert EmptyClientList();

        bytes32 t1 = bytes(tag1).length == 0 ? bytes32(0) : keccak256(bytes(tag1));
        bytes32 t2 = bytes(tag2).length == 0 ? bytes32(0) : keccak256(bytes(tag2));

        // Fixed-precision accumulator at 18 decimals to safely average heterogeneous valueDecimals.
        int256 totalScaled = 0;
        uint64 matched = 0;
        uint8 maxDecimals = 0;

        for (uint256 ci = 0; ci < clientAddresses.length; ci++) {
            address client = clientAddresses[ci];
            uint64 last = _lastIndex[agentId][client];
            for (uint64 idx = 1; idx <= last; idx++) {
                Feedback storage fb = _feedback[agentId][client][idx];
                if (fb.isRevoked) continue;
                if (t1 != bytes32(0) && keccak256(bytes(fb.tag1)) != t1) continue;
                if (t2 != bytes32(0) && keccak256(bytes(fb.tag2)) != t2) continue;

                int256 scaled = int256(fb.value) * int256(10 ** (18 - uint256(fb.valueDecimals)));
                totalScaled += scaled;
                matched++;
                if (fb.valueDecimals > maxDecimals) maxDecimals = fb.valueDecimals;
            }
        }

        if (matched == 0) {
            return (0, 0, 0);
        }

        int256 avgScaled = totalScaled / int256(uint256(matched));
        // Down-scale from 18 decimals to maxDecimals (min precision that preserves all inputs).
        int256 finalValue = avgScaled / int256(10 ** (18 - uint256(maxDecimals)));

        return (matched, int128(finalValue), maxDecimals);
    }

    function readFeedback(uint256 agentId, address clientAddress, uint64 feedbackIndex)
        external
        view
        returns (int128 value, uint8 valueDecimals, string memory tag1, string memory tag2, bool isRevoked)
    {
        Feedback storage fb = _feedback[agentId][clientAddress][feedbackIndex];
        return (fb.value, fb.valueDecimals, fb.tag1, fb.tag2, fb.isRevoked);
    }

    function readAllFeedback(
        uint256 agentId,
        address[] calldata clientAddresses,
        string calldata tag1,
        string calldata tag2,
        bool includeRevoked
    )
        external
        view
        returns (
            address[] memory clients,
            uint64[] memory feedbackIndexes,
            int128[] memory values,
            uint8[] memory valueDecimalsList,
            string[] memory tag1s,
            string[] memory tag2s,
            bool[] memory revokedStatuses
        )
    {
        bytes32 t1 = bytes(tag1).length == 0 ? bytes32(0) : keccak256(bytes(tag1));
        bytes32 t2 = bytes(tag2).length == 0 ? bytes32(0) : keccak256(bytes(tag2));

        // First pass: count
        uint256 count = 0;
        for (uint256 ci = 0; ci < clientAddresses.length; ci++) {
            address c = clientAddresses[ci];
            uint64 last = _lastIndex[agentId][c];
            for (uint64 idx = 1; idx <= last; idx++) {
                Feedback storage fb = _feedback[agentId][c][idx];
                if (!includeRevoked && fb.isRevoked) continue;
                if (t1 != bytes32(0) && keccak256(bytes(fb.tag1)) != t1) continue;
                if (t2 != bytes32(0) && keccak256(bytes(fb.tag2)) != t2) continue;
                count++;
            }
        }

        clients = new address[](count);
        feedbackIndexes = new uint64[](count);
        values = new int128[](count);
        valueDecimalsList = new uint8[](count);
        tag1s = new string[](count);
        tag2s = new string[](count);
        revokedStatuses = new bool[](count);

        // Second pass: fill
        uint256 j = 0;
        for (uint256 ci = 0; ci < clientAddresses.length; ci++) {
            address c = clientAddresses[ci];
            uint64 last = _lastIndex[agentId][c];
            for (uint64 idx = 1; idx <= last; idx++) {
                Feedback storage fb = _feedback[agentId][c][idx];
                if (!includeRevoked && fb.isRevoked) continue;
                if (t1 != bytes32(0) && keccak256(bytes(fb.tag1)) != t1) continue;
                if (t2 != bytes32(0) && keccak256(bytes(fb.tag2)) != t2) continue;

                clients[j] = c;
                feedbackIndexes[j] = idx;
                values[j] = fb.value;
                valueDecimalsList[j] = fb.valueDecimals;
                tag1s[j] = fb.tag1;
                tag2s[j] = fb.tag2;
                revokedStatuses[j] = fb.isRevoked;
                j++;
            }
        }
    }

    function getResponseCount(
        uint256 agentId,
        address clientAddress,
        uint64 feedbackIndex,
        address[] calldata responders
    ) external view returns (uint64 total) {
        for (uint256 i = 0; i < responders.length; i++) {
            total += _responseCount[agentId][clientAddress][feedbackIndex][responders[i]];
        }
    }

    function getClients(uint256 agentId) external view returns (address[] memory) {
        return _clients[agentId];
    }

    function getLastIndex(uint256 agentId, address clientAddress) external view returns (uint64) {
        return _lastIndex[agentId][clientAddress];
    }

    // -----------------------------------------------------------------------
    // Internal
    // -----------------------------------------------------------------------

    function _safeOwnerOf(uint256 agentId) internal view returns (address) {
        try _identityRegistry.ownerOf(agentId) returns (address owner) {
            if (owner == address(0)) revert AgentNotFound(agentId);
            return owner;
        } catch {
            revert AgentNotFound(agentId);
        }
    }
}
