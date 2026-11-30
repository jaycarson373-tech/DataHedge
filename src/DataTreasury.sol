// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// @title DataTreasury — the Data Hedge flywheel, on-chain and auditable
/// @notice The flywheel: the Data Hedge token's creator fees flow here, and this treasury funds
///         one thing — data aggregation. More trading → more fees → more sources and faster reads
///         → sharper signals → more trading. Unlike an opaque "fees go to a wallet we control",
///         every inflow and every outflow is logged on-chain, outflows can only go to
///         pre-approved data-operations recipients, and the running total ever spent on data is
///         public. Accepts both the native gas token and a configurable ERC-20 fee token.
contract DataTreasury {
    address public governance;

    /// @notice Addresses allowed to receive data-funding outflows (indexers, data vendors, infra).
    mapping(address => bool) public isDataOps;

    /// @notice Cumulative native wei ever routed to data ops (transparency counter).
    uint256 public totalNativeFunded;
    /// @notice Cumulative ERC-20 units ever routed to data ops, per token.
    mapping(address => uint256) public totalTokenFunded;

    event GovernanceTransferred(address indexed from, address indexed to);
    event DataOpsSet(address indexed recipient, bool allowed);
    event FeesReceived(address indexed from, uint256 amount);
    event TokenFeesNoted(address indexed token, address indexed from, uint256 amount);
    event DataFundedNative(address indexed recipient, uint256 amount, string memo);
    event DataFundedToken(address indexed token, address indexed recipient, uint256 amount, string memo);

    error NotGovernance();
    error NotDataOps();
    error ZeroAddress();
    error TransferFailed();

    modifier onlyGovernance() {
        if (msg.sender != governance) revert NotGovernance();
        _;
    }

    constructor(address governance_) {
        if (governance_ == address(0)) revert ZeroAddress();
        governance = governance_;
        emit GovernanceTransferred(address(0), governance_);
    }

    /// @notice Receive native-token creator fees (the flywheel inflow).
    receive() external payable {
        emit FeesReceived(msg.sender, msg.value);
    }

    /// @notice Optional explicit note of an ERC-20 fee deposit for a clean on-chain record.
    ///         (ERC-20s can also just be transferred in; this only emits an event.)
    function noteTokenFees(address token, uint256 amount) external {
        emit TokenFeesNoted(token, msg.sender, amount);
    }

    /// @notice Send accumulated native fees to an approved data-ops recipient, with a public memo.
    function fundDataNative(address recipient, uint256 amount, string calldata memo) external onlyGovernance {
        if (!isDataOps[recipient]) revert NotDataOps();
        totalNativeFunded += amount;
        (bool ok,) = recipient.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit DataFundedNative(recipient, amount, memo);
    }

    /// @notice Send accumulated ERC-20 fees to an approved data-ops recipient, with a public memo.
    function fundDataToken(address token, address recipient, uint256 amount, string calldata memo)
        external
        onlyGovernance
    {
        if (!isDataOps[recipient]) revert NotDataOps();
        totalTokenFunded[token] += amount;
        _safeTransfer(token, recipient, amount);
        emit DataFundedToken(token, recipient, amount, memo);
    }

    function setDataOps(address recipient, bool allowed) external onlyGovernance {
        if (recipient == address(0)) revert ZeroAddress();
        isDataOps[recipient] = allowed;
        emit DataOpsSet(recipient, allowed);
    }

    function transferGovernance(address to) external onlyGovernance {
        if (to == address(0)) revert ZeroAddress();
        emit GovernanceTransferred(governance, to);
        governance = to;
    }

    function _safeTransfer(address token, address to, uint256 amount) internal {
        (bool ok, bytes memory ret) = token.call(abi.encodeWithSelector(0xa9059cbb, to, amount));
        if (!ok || (ret.length != 0 && !abi.decode(ret, (bool)))) revert TransferFailed();
    }
}
