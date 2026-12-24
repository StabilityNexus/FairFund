// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {FundingVault} from "../../src/FundingVault.sol";
import {FairFund} from "../../src/FairFund.sol";
import {MockERC20} from "../../src/mocks/MockERC20.sol";

/// @dev `vm.cool` is not in the vendored forge-std 1.8.2 Vm interface yet.
interface IVmCool {
    function cool(address target) external;
}

/// @dev Regression test for issue #99: proposal spam must not lock the vault.
contract FundingVaultProposalSpamTest is Test {
    /// @dev Gas cap per transaction on Ethereum mainnet since EIP-7825 (2^24).
    uint256 constant TX_GAS_CAP = 16_777_216;
    uint256 constant DEPOSIT = 100e6;

    function test_ProposalSpamDoesNotLockVault() public {
        address depositor = makeAddr("depositor");
        address attacker = makeAddr("attacker");

        FairFund fairFund = new FairFund(5);
        MockERC20 fundingToken = new MockERC20("FundingToken", "FTK");
        MockERC20 votingToken = new MockERC20("VotingToken", "VTK");
        FundingVault vault = FundingVault(
            fairFund.deployFundingVault(
                address(fundingToken), address(votingToken), 1, DEPOSIT, block.timestamp + 1 days
            )
        );

        fundingToken.mint(depositor, DEPOSIT);
        vm.startPrank(depositor);
        fundingToken.approve(address(vault), DEPOSIT);
        vault.deposit(DEPOSIT);
        vm.stopPrank();

        // The attacker submits as many proposals with 8 KB metadata as the vault takes,
        // and puts one vote on each so they are accepted and paid in distributeFunds.
        bytes memory metadata = new bytes(8 * 1024);
        for (uint256 i; i < metadata.length; i++) {
            metadata[i] = "a";
        }
        uint256 attempts = 150;
        votingToken.mint(attacker, attempts);
        vm.startPrank(attacker);
        votingToken.approve(address(vault), attempts);
        vault.register(attempts);
        for (uint256 i; i < attempts; i++) {
            try vault.submitProposal(string(metadata), 1, 1, attacker) returns (uint256 id) {
                vault.voteOnProposal(id, 1);
            } catch {
                break;
            }
        }
        vm.stopPrank();

        vm.warp(block.timestamp + 2 days);
        // A test runs as one transaction, so make storage cold again as in a real distributeFunds call.
        IVmCool(address(vm)).cool(address(vault));
        IVmCool(address(vm)).cool(address(fundingToken));
        IVmCool(address(vm)).cool(address(fairFund));
        IVmCool(address(vm)).cool(vault.getVotingPowerToken());

        vault.distributeFunds{gas: TX_GAS_CAP}();

        uint256 distributed = vault.getTotalFundsDistributed();
        assertEq(distributed, vault.getTotalProposals(), "each spam proposal got its minimum of 1");
        vm.prank(depositor);
        vault.withdrawRemaining();
        assertEq(fundingToken.balanceOf(depositor), DEPOSIT - distributed, "depositor got the rest back");
        assertEq(vault.getTotalProposals(), 100, "the vault took proposals up to its cap");
    }
}
