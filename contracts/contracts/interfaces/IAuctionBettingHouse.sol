// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title IAuctionBettingHouse
/// @notice External surface for the NFT auction house and integrated betting pools.
interface IAuctionBettingHouse {
    enum AuctionStatus {
        None,
        Scheduled,
        Live,
        SettledSold,
        SettledUnsold,
        Cancelled
    }

    enum MarketKind {
        ReserveMet,
        PriceOverUnder,
        BidCountOverUnder,
        HammerBand
    }

    struct Auction {
        uint256 id;
        address nft;
        uint256 tokenId;
        address seller;
        uint256 reservePrice;
        uint256 minIncrementBps;
        uint64 startTime;
        uint64 endTime;
        uint64 originalEndTime;
        uint64 bettingCloseTime;
        uint64 extensionWindow;
        uint64 extensionDuration;
        uint8 maxExtensions;
        uint8 extensionsUsed;
        address highestBidder;
        uint256 highestBid;
        uint32 bidCount;
        uint32 uniqueBidders;
        AuctionStatus status;
        bool nftClaimed;
        string metadataURI;
    }

    struct Market {
        uint256 id;
        uint256 auctionId;
        MarketKind kind;
        uint256 line;
        uint64 closeTime;
        uint256 totalPool;
        uint8 outcomeCount;
        uint8 winningOutcome;
        bool settled;
        bool voided;
    }

    event AuctionCreated(
        uint256 indexed auctionId,
        address indexed nft,
        uint256 indexed tokenId,
        address seller,
        uint256 reservePrice,
        uint64 startTime,
        uint64 endTime
    );
    event BidPlaced(
        uint256 indexed auctionId,
        address indexed bidder,
        uint256 amount,
        uint64 endTime,
        uint32 bidCount
    );
    event AuctionExtended(uint256 indexed auctionId, uint64 newEndTime, uint8 extensionsUsed);
    event AuctionSettled(
        uint256 indexed auctionId,
        AuctionStatus status,
        address winner,
        uint256 hammerPrice,
        uint256 sellerProceeds,
        uint256 fee
    );
    event AuctionCancelled(uint256 indexed auctionId);
    event MarketCreated(
        uint256 indexed marketId,
        uint256 indexed auctionId,
        MarketKind kind,
        uint256 line,
        uint8 outcomeCount
    );
    event BetPlaced(
        uint256 indexed marketId,
        uint256 indexed auctionId,
        address indexed bettor,
        uint8 outcome,
        uint256 amount,
        uint256 outcomePool,
        uint256 totalPool
    );
    event MarketSettled(
        uint256 indexed marketId,
        uint256 indexed auctionId,
        uint8 winningOutcome,
        bool voided,
        uint256 rake
    );
    event BetClaimed(uint256 indexed marketId, address indexed bettor, uint256 payout);
    event Withdrawn(address indexed account, uint256 amount);
    event NftClaimed(uint256 indexed auctionId, address indexed to, address nft, uint256 tokenId);
    event FeesSwept(address indexed to, uint256 amount);

    function createAuction(
        address nft,
        uint256 tokenId,
        uint256 reservePrice,
        uint256 minIncrementBps,
        uint64 startTime,
        uint64 duration,
        uint64 bettingCutoff,
        uint64 extensionWindow,
        uint64 extensionDuration,
        uint8 maxExtensions,
        uint256 priceLine,
        uint256 bidCountLine,
        string calldata metadataURI
    ) external returns (uint256 auctionId);

    function bid(uint256 auctionId) external payable;

    function placeBet(uint256 marketId, uint8 outcome) external payable;

    function settleAuction(uint256 auctionId) external;

    function cancelAuction(uint256 auctionId) external;

    function emergencyCancel(uint256 auctionId) external;

    function claimNft(uint256 auctionId) external;

    function reclaimNft(uint256 auctionId) external;

    function claimBet(uint256 marketId) external;

    function withdraw() external;

    function getAuction(uint256 auctionId) external view returns (Auction memory);

    function getMarket(uint256 marketId) external view returns (Market memory);

    function getAuctionMarkets(uint256 auctionId) external view returns (uint256[] memory);

    function getAuctions(uint256 offset, uint256 limit) external view returns (Auction[] memory);

    function pendingReturns(address account) external view returns (uint256);
}
