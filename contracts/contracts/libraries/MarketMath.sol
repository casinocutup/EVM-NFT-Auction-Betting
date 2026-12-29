// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title MarketMath
/// @notice Pure helpers for hammer bands, over/under resolution, and parimutuel payouts.
library MarketMath {
    uint256 internal constant BPS = 10_000;

    error InvalidBand();

    /// @notice Classify a hammer price relative to reserve.
    /// @dev Band 0 = unsold / below reserve. Band 1 = [1.0x, 1.5x). Band 2 = [1.5x, 2.5x). Band 3 = 2.5x+.
    function hammerBand(uint256 hammerPrice, uint256 reservePrice, bool sold)
        internal
        pure
        returns (uint8)
    {
        if (!sold || hammerPrice < reservePrice) {
            return 0;
        }
        uint256 lowCap = (reservePrice * 15_000) / BPS;
        uint256 midCap = (reservePrice * 25_000) / BPS;
        if (hammerPrice < lowCap) {
            return 1;
        }
        if (hammerPrice < midCap) {
            return 2;
        }
        return 3;
    }

    /// @notice Over/under resolution. A print equal to the line counts as Over.
    function overUnder(uint256 value, uint256 line) internal pure returns (uint8) {
        return value >= line ? 1 : 0;
    }

    /// @notice Parimutuel payout: stake share of the post-rake pool.
    function payout(uint256 stake, uint256 winningPool, uint256 distributable)
        internal
        pure
        returns (uint256)
    {
        if (stake == 0 || winningPool == 0) {
            return 0;
        }
        return (stake * distributable) / winningPool;
    }

    function rakeAmount(uint256 totalPool, uint256 rakeBps) internal pure returns (uint256) {
        return (totalPool * rakeBps) / BPS;
    }

    function minNextBid(uint256 highestBid, uint256 reservePrice, uint256 minIncrementBps)
        internal
        pure
        returns (uint256)
    {
        if (highestBid == 0) {
            return reservePrice;
        }
        uint256 increment = (highestBid * minIncrementBps) / BPS;
        if (increment == 0) {
            increment = 1;
        }
        return highestBid + increment;
    }
}
