// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {SignalOracle} from "../src/SignalOracle.sol";
import {DataTreasury} from "../src/DataTreasury.sol";

contract MockERC20 {
    mapping(address => uint256) public balanceOf;

    function mint(address to, uint256 amt) external {
        balanceOf[to] += amt;
    }

    function transfer(address to, uint256 amt) external returns (bool) {
        balanceOf[msg.sender] -= amt;
        balanceOf[to] += amt;
        return true;
    }
}

contract SignalOracleTest is Test {
    SignalOracle oracle;
    address gov = address(0x6);
    address p1 = address(0xA1);
    address p2 = address(0xA2);
    address p3 = address(0xA3);
    bytes32 constant BTC = keccak256("BTC-PERP");

    function setUp() public {
        vm.prank(gov);
        oracle = new SignalOracle(gov, 1 hours);
        vm.startPrank(gov);
        oracle.setPublisher(p1, true);
        oracle.setPublisher(p2, true);
        oracle.setPublisher(p3, true);
        vm.stopPrank();
    }

    function test_OnlyPublisherCanPublish() public {
        vm.expectRevert(SignalOracle.NotPublisher.selector);
        oracle.publish(BTC, 50, bytes32(0));
    }

    function test_ScoreBounds() public {
        vm.prank(p1);
        vm.expectRevert(SignalOracle.ScoreOutOfRange.selector);
        oracle.publish(BTC, 101, bytes32(0));
    }

    function test_PublishAndNeutralWeightedScore() public {
        vm.prank(p1);
        oracle.publish(BTC, 80, keccak256("rowsA"));
        vm.prank(p2);
        oracle.publish(BTC, -20, keccak256("rowsB"));
        (int256 score, uint256 n) = oracle.altScore(BTC);
        // both neutral weight -> simple mean (80 + -20)/2 = 30
        assertEq(score, 30);
        assertEq(n, 2);
        assertTrue(oracle.hasLiveSignal(BTC));
    }

    function test_AppendOnlyChainedHash() public {
        bytes32 h0 = oracle.headHash();
        assertEq(h0, bytes32(0));
        vm.prank(p1);
        oracle.publish(BTC, 10, keccak256("a"));
        bytes32 h1 = oracle.headHash();
        assertTrue(h1 != h0);
        assertEq(oracle.readingCount(), 1);
        vm.prank(p1);
        oracle.publish(BTC, 20, keccak256("b")); // same publisher refresh -> still appends
        bytes32 h2 = oracle.headHash();
        assertTrue(h2 != h1);
        assertEq(oracle.readingCount(), 2);
        // latest-per-publisher pointer updated to the newer reading
        (int8 sc,,,) = oracle.latest(BTC, p1);
        assertEq(sc, 20);
        // but market still has exactly one unique publisher
        assertEq(oracle.marketPublisherCount(BTC), 1);
    }

    function test_Staleness() public {
        vm.prank(p1);
        oracle.publish(BTC, 60, bytes32(0));
        (, uint256 n) = oracle.altScore(BTC);
        assertEq(n, 1);
        vm.warp(block.timestamp + 2 hours);
        (int256 score, uint256 n2) = oracle.altScore(BTC);
        assertEq(n2, 0);
        assertEq(score, 0);
        assertFalse(oracle.hasLiveSignal(BTC));
    }

    function test_SettlementBuildsTrackRecordAndWeights() public {
        // p1 bullish (right), p2 bearish (wrong) on an up move
        vm.prank(p1);
        oracle.publish(BTC, 50, bytes32(0));
        vm.prank(p2);
        oracle.publish(BTC, -50, bytes32(0));

        vm.prank(gov);
        oracle.settle(BTC, 120); // +1.2% realized

        (uint64 c1, uint64 t1) = oracle.accuracyOf(p1);
        (uint64 c2, uint64 t2) = oracle.accuracyOf(p2);
        assertEq(c1, 1);
        assertEq(t1, 1);
        assertEq(c2, 0);
        assertEq(t2, 1);

        // p1 now 100% -> weight 20000; p2 0% -> weight 0 (ignored)
        assertEq(oracle.weightBps(p1), 20_000);
        assertEq(oracle.weightBps(p2), 0);

        // refresh signals; score should now be dominated entirely by p1
        vm.prank(p1);
        oracle.publish(BTC, 40, bytes32(0));
        vm.prank(p2);
        oracle.publish(BTC, -90, bytes32(0));
        (int256 score, uint256 n) = oracle.altScore(BTC);
        assertEq(score, 40); // p2 fully discredited, contributes 0 weight
        assertEq(n, 1); // only p1 counts
    }

    function test_ZeroScoreIsNoBet() public {
        vm.prank(p1);
        oracle.publish(BTC, 0, bytes32(0));
        vm.prank(gov);
        oracle.settle(BTC, 500);
        (uint64 c, uint64 t) = oracle.accuracyOf(p1);
        assertEq(c, 0);
        assertEq(t, 0); // never bet, so track record untouched
    }

    function test_OnlyGovernanceSettlesAndAdmins() public {
        vm.prank(p1);
        vm.expectRevert(SignalOracle.NotGovernance.selector);
        oracle.settle(BTC, 100);

        vm.prank(p1);
        vm.expectRevert(SignalOracle.NotGovernance.selector);
        oracle.setPublisher(p3, false);
    }
}

contract DataTreasuryTest is Test {
    DataTreasury treasury;
    address gov = address(0x6);
    address ops = address(0xDA7A);
    address rando = address(0xBAD);

    function setUp() public {
        treasury = new DataTreasury(gov);
        vm.prank(gov);
        treasury.setDataOps(ops, true);
    }

    function test_ReceiveFeesAndFundNative() public {
        vm.deal(address(this), 10 ether);
        (bool ok,) = address(treasury).call{value: 5 ether}("");
        assertTrue(ok);
        assertEq(address(treasury).balance, 5 ether);

        vm.prank(gov);
        treasury.fundDataNative(ops, 2 ether, "upbit premium feed - nov");
        assertEq(ops.balance, 2 ether);
        assertEq(treasury.totalNativeFunded(), 2 ether);
    }

    function test_CannotFundUnapprovedRecipient() public {
        vm.deal(address(treasury), 5 ether);
        vm.prank(gov);
        vm.expectRevert(DataTreasury.NotDataOps.selector);
        treasury.fundDataNative(rando, 1 ether, "x");
    }

    function test_OnlyGovernanceFunds() public {
        vm.deal(address(treasury), 5 ether);
        vm.prank(rando);
        vm.expectRevert(DataTreasury.NotGovernance.selector);
        treasury.fundDataNative(ops, 1 ether, "x");
    }

    function test_FundToken() public {
        MockERC20 token = new MockERC20();
        token.mint(address(treasury), 1_000e18);
        vm.prank(gov);
        treasury.fundDataToken(address(token), ops, 400e18, "github + ct logs indexer");
        assertEq(token.balanceOf(ops), 400e18);
        assertEq(treasury.totalTokenFunded(address(token)), 400e18);
    }
}
