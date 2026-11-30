// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// @title ISignalOracle
/// @notice Read interface for the Data Hedge composite alt-data score. Any protocol
///         (vaults, lending markets, structured products) can consume a market's live,
///         accuracy-weighted Alt Score on-chain without trusting an off-chain API.
interface ISignalOracle {
    /// @notice Composite Alt Score for `market`, in the range [-100, 100].
    /// @return score        Accuracy-weighted mean of fresh signals (0 if none are live).
    /// @return contributing Number of non-stale signals that fed the score.
    function altScore(bytes32 market) external view returns (int256 score, uint256 contributing);

    /// @notice True when at least one non-stale signal exists for `market`.
    function hasLiveSignal(bytes32 market) external view returns (bool);
}
