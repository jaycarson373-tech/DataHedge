// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {ISignalOracle} from "./interfaces/ISignalOracle.sol";

/// @title SignalOracle — the Data Hedge on-chain alt-data engine
/// @notice Alternative-data signals for perp markets, published and scored entirely on-chain.
///
/// Where off-chain "alt-data" products ask you to trust their backtests, Data Hedge makes the
/// whole pipeline verifiable:
///
///  1. Append-only publication. Each reading is a new entry; the latest-per-publisher pointer
///     updates but nothing is deleted, and every write folds into a chained commit hash
///     ({headHash}) so the full stream is tamper-evident — any rewrite of history is detectable.
///  2. Staleness. Every signal carries its own timestamp and drops out of the score after
///     {signalTTL}, so each source runs on its own clock.
///  3. Provable track record. {settle} records a market's realized return for a period and scores
///     every live signal's *direction* against it, accumulating each publisher's on-chain hit rate.
///  4. Accuracy-weighted aggregation. {altScore} is the mean of fresh signals weighted by each
///     publisher's realized accuracy, so persistently-wrong publishers fade and good ones compound.
///
/// Scores are integers in [-100, 100]: negative = bearish, positive = bullish, magnitude = conviction.
contract SignalOracle is ISignalOracle {
    int256 internal constant MAX_SCORE = 100;
    uint256 internal constant NEUTRAL_WEIGHT_BPS = 10_000; // weight of an un-scored (new) publisher

    struct Signal {
        int8 score; // [-100, 100]
        uint64 timestamp; // when published
        bytes32 dataHash; // commitment to the off-chain reading that produced it
        bool exists;
    }

    struct Accuracy {
        uint64 correct; // directional hits at settlement
        uint64 total; // directional bets scored
    }

    // --- governance ---
    address public governance;
    mapping(address => bool) public isPublisher;

    // --- config ---
    uint64 public signalTTL; // seconds a signal stays "live"

    // --- signal state ---
    // market => publisher => latest signal
    mapping(bytes32 => mapping(address => Signal)) public latest;
    // market => list of publishers that have ever published to it
    mapping(bytes32 => address[]) internal _marketPublishers;
    mapping(bytes32 => mapping(address => bool)) internal _seen;

    // --- track record ---
    mapping(address => Accuracy) public accuracyOf;

    // --- tamper-evident log ---
    bytes32 public headHash; // chained hash of every reading ever published
    uint256 public readingCount;

    event GovernanceTransferred(address indexed from, address indexed to);
    event PublisherSet(address indexed publisher, bool allowed);
    event SignalTTLSet(uint64 ttl);
    event SignalPublished(
        bytes32 indexed market,
        address indexed publisher,
        int8 score,
        bytes32 dataHash,
        bytes32 headHash,
        uint256 index
    );
    event Settled(bytes32 indexed market, int256 realizedReturnBps, uint256 scoredPublishers);

    error NotGovernance();
    error NotPublisher();
    error ScoreOutOfRange();
    error ZeroAddress();
    error BadTTL();

    modifier onlyGovernance() {
        if (msg.sender != governance) revert NotGovernance();
        _;
    }

    constructor(address governance_, uint64 signalTTL_) {
        if (governance_ == address(0)) revert ZeroAddress();
        if (signalTTL_ == 0) revert BadTTL();
        governance = governance_;
        signalTTL = signalTTL_;
        emit GovernanceTransferred(address(0), governance_);
        emit SignalTTLSet(signalTTL_);
    }

    // --------------------------------------------------------------------- publish

    /// @notice Publish (or refresh) a signal for `market`. Append-only: the prior reading is kept
    ///         in the event log and folded into {headHash}; only the latest-per-publisher pointer
    ///         used for scoring is overwritten.
    /// @param market   Opaque market id (e.g. keccak of the Hyperliquid market symbol).
    /// @param score    Signal value in [-100, 100].
    /// @param dataHash Commitment to the off-chain reading (source rows, methodology, etc.).
    function publish(bytes32 market, int8 score, bytes32 dataHash) external {
        if (!isPublisher[msg.sender]) revert NotPublisher();
        if (score < -MAX_SCORE || score > MAX_SCORE) revert ScoreOutOfRange();

        latest[market][msg.sender] =
            Signal({score: score, timestamp: uint64(block.timestamp), dataHash: dataHash, exists: true});

        if (!_seen[market][msg.sender]) {
            _seen[market][msg.sender] = true;
            _marketPublishers[market].push(msg.sender);
        }

        headHash = keccak256(
            abi.encode(headHash, market, msg.sender, score, dataHash, block.timestamp, block.number)
        );
        uint256 index = readingCount++;
        emit SignalPublished(market, msg.sender, score, dataHash, headHash, index);
    }

    // --------------------------------------------------------------------- read

    /// @inheritdoc ISignalOracle
    function altScore(bytes32 market) public view returns (int256 score, uint256 contributing) {
        address[] storage pubs = _marketPublishers[market];
        int256 weightedSum;
        uint256 weightTotal;
        uint256 cutoff = block.timestamp > signalTTL ? block.timestamp - signalTTL : 0;

        for (uint256 i; i < pubs.length; ++i) {
            Signal storage s = latest[market][pubs[i]];
            if (!s.exists || s.timestamp < cutoff) continue; // stale or none
            uint256 w = weightBps(pubs[i]);
            if (w == 0) continue; // fully discredited publisher
            weightedSum += int256(s.score) * int256(w);
            weightTotal += w;
            unchecked {
                ++contributing;
            }
        }
        if (weightTotal == 0) return (0, 0);
        score = weightedSum / int256(weightTotal);
        if (score > MAX_SCORE) score = MAX_SCORE;
        if (score < -MAX_SCORE) score = -MAX_SCORE;
    }

    /// @inheritdoc ISignalOracle
    function hasLiveSignal(bytes32 market) external view returns (bool) {
        (, uint256 contributing) = altScore(market);
        return contributing != 0;
    }

    /// @notice Publisher weight in bps from their realized hit rate. New publishers score neutral
    ///         (10000). 50% hit rate ≈ neutral, 100% ≈ 2x, 0% ≈ 0 (ignored).
    function weightBps(address publisher) public view returns (uint256) {
        Accuracy storage a = accuracyOf[publisher];
        if (a.total == 0) return NEUTRAL_WEIGHT_BPS;
        return (uint256(a.correct) * 2 * NEUTRAL_WEIGHT_BPS) / uint256(a.total);
    }

    /// @notice Number of publishers that have ever published to `market`.
    function marketPublisherCount(bytes32 market) external view returns (uint256) {
        return _marketPublishers[market].length;
    }

    function marketPublisherAt(bytes32 market, uint256 i) external view returns (address) {
        return _marketPublishers[market][i];
    }

    // --------------------------------------------------------------------- settle

    /// @notice Record a market's realized return for the period just ended and score every live
    ///         signal's direction against it, updating each publisher's on-chain track record.
    ///         A signal only "bets" when its score is non-zero; sign agreement with the realized
    ///         return counts as a hit. Realized return of zero scores nothing.
    /// @param market             Market id.
    /// @param realizedReturnBps  Signed realized return of the period, in basis points.
    function settle(bytes32 market, int256 realizedReturnBps) external onlyGovernance {
        address[] storage pubs = _marketPublishers[market];
        uint256 cutoff = block.timestamp > signalTTL ? block.timestamp - signalTTL : 0;
        uint256 scored;

        for (uint256 i; i < pubs.length; ++i) {
            address p = pubs[i];
            Signal storage s = latest[market][p];
            if (!s.exists || s.timestamp < cutoff) continue;
            if (s.score == 0 || realizedReturnBps == 0) continue; // no directional bet

            Accuracy storage a = accuracyOf[p];
            a.total += 1;
            bool hit = (s.score > 0 && realizedReturnBps > 0) || (s.score < 0 && realizedReturnBps < 0);
            if (hit) a.correct += 1;
            unchecked {
                ++scored;
            }
        }
        emit Settled(market, realizedReturnBps, scored);
    }

    // --------------------------------------------------------------------- admin

    function setPublisher(address publisher, bool allowed) external onlyGovernance {
        if (publisher == address(0)) revert ZeroAddress();
        isPublisher[publisher] = allowed;
        emit PublisherSet(publisher, allowed);
    }

    function setSignalTTL(uint64 ttl) external onlyGovernance {
        if (ttl == 0) revert BadTTL();
        signalTTL = ttl;
        emit SignalTTLSet(ttl);
    }

    function transferGovernance(address to) external onlyGovernance {
        if (to == address(0)) revert ZeroAddress();
        emit GovernanceTransferred(governance, to);
        governance = to;
    }
}
