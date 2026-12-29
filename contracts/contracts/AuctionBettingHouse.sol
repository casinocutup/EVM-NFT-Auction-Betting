// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {IERC721Receiver} from "@openzeppelin/contracts/token/ERC721/IERC721Receiver.sol";
import {Ownable2Step, Ownable} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {MarketMath} from "./libraries/MarketMath.sol";
import {IAuctionBettingHouse} from "./interfaces/IAuctionBettingHouse.sol";

/// @title AuctionBettingHouse
/// @notice English NFT prize auctions with automatically opened parimutuel betting markets.
/// @dev ETH bids and bets use a pull-payment ledger. Betting closes before the auction clock
///      so late bids cannot be used to snipe open markets. Anti-snipe extensions never reopen betting.
contract AuctionBettingHouse is IAuctionBettingHouse, Ownable2Step, ReentrancyGuard, Pausable, IERC721Receiver {
    uint256 public constant BPS = 10_000;
    uint256 public constant MAX_FEE_BPS = 1_000;
    uint64 public constant MIN_DURATION = 15 minutes;
    uint64 public constant MAX_DURATION = 14 days;
    uint256 public constant DEFAULT_MIN_INCREMENT_BPS = 500;

    uint256 public auctionCount;
    uint256 public marketCount;
    uint256 public auctionFeeBps;
    uint256 public bettingRakeBps;
    uint256 public minBet;
    uint256 public maxBet;
    uint256 public accruedFees;
    address public treasury;

    mapping(address => bool) public operators;
    mapping(uint256 => Auction) private _auctions;
    mapping(uint256 => Market) private _markets;
    mapping(uint256 => uint256[]) private _auctionMarkets;
    mapping(uint256 => mapping(address => bool)) public hasBid;
    mapping(uint256 => mapping(uint8 => uint256)) public outcomePools;
    mapping(uint256 => mapping(address => mapping(uint8 => uint256))) public stakes;
    mapping(uint256 => mapping(address => bool)) public betClaimed;
    mapping(address => uint256) public pendingReturns;

    error NotOperator();
    error ZeroAddress();
    error InvalidFee();
    error InvalidDuration();
    error InvalidTimes();
    error InvalidReserve();
    error InvalidIncrement();
    error InvalidBetLimits();
    error AuctionNotFound();
    error MarketNotFound();
    error AuctionNotOpen();
    error AuctionNotEnded();
    error AuctionAlreadySettled();
    error BiddingClosed();
    error BidTooLow(uint256 required);
    error BettingClosed();
    error InvalidOutcome();
    error BetOutOfRange();
    error NothingToWithdraw();
    error TransferFailed();
    error NotWinner();
    error NotSeller();
    error NftAlreadyClaimed();
    error WrongNftStatus();
    error CancelNotAllowed();
    error AlreadyClaimed();
    error MarketNotSettled();
    error NoStake();
    error UnsafeRecipient();

    event OperatorUpdated(address indexed operator, bool allowed);
    event FeesUpdated(uint256 auctionFeeBps, uint256 bettingRakeBps);
    event BetLimitsUpdated(uint256 minBet, uint256 maxBet);
    event TreasuryUpdated(address indexed treasury);
    event SellerCredited(uint256 indexed auctionId, address indexed seller, uint256 amount);

    modifier onlyOperator() {
        if (!operators[msg.sender] && msg.sender != owner()) revert NotOperator();
        _;
    }

    constructor(
        address initialOwner,
        address treasury_,
        uint256 auctionFeeBps_,
        uint256 bettingRakeBps_,
        uint256 minBet_,
        uint256 maxBet_
    ) Ownable(initialOwner) {
        if (treasury_ == address(0) || initialOwner == address(0)) revert ZeroAddress();
        if (auctionFeeBps_ > MAX_FEE_BPS || bettingRakeBps_ > MAX_FEE_BPS) revert InvalidFee();
        if (minBet_ == 0 || maxBet_ < minBet_) revert InvalidBetLimits();

        treasury = treasury_;
        auctionFeeBps = auctionFeeBps_;
        bettingRakeBps = bettingRakeBps_;
        minBet = minBet_;
        maxBet = maxBet_;
        operators[initialOwner] = true;
    }

    // -------------------------------------------------------------------------
    // Admin
    // -------------------------------------------------------------------------

    function setOperator(address operator, bool allowed) external onlyOwner {
        if (operator == address(0)) revert ZeroAddress();
        operators[operator] = allowed;
        emit OperatorUpdated(operator, allowed);
    }

    function setFees(uint256 auctionFeeBps_, uint256 bettingRakeBps_) external onlyOwner {
        if (auctionFeeBps_ > MAX_FEE_BPS || bettingRakeBps_ > MAX_FEE_BPS) revert InvalidFee();
        auctionFeeBps = auctionFeeBps_;
        bettingRakeBps = bettingRakeBps_;
        emit FeesUpdated(auctionFeeBps_, bettingRakeBps_);
    }

    function setBetLimits(uint256 minBet_, uint256 maxBet_) external onlyOwner {
        if (minBet_ == 0 || maxBet_ < minBet_) revert InvalidBetLimits();
        minBet = minBet_;
        maxBet = maxBet_;
        emit BetLimitsUpdated(minBet_, maxBet_);
    }

    function setTreasury(address treasury_) external onlyOwner {
        if (treasury_ == address(0)) revert ZeroAddress();
        treasury = treasury_;
        emit TreasuryUpdated(treasury_);
    }

    function pause() external onlyOwner {
        _pause();
    }

    function unpause() external onlyOwner {
        _unpause();
    }

    function sweepFees() external onlyOwner nonReentrant {
        uint256 amount = accruedFees;
        if (amount == 0) revert NothingToWithdraw();
        accruedFees = 0;
        _sendValue(treasury, amount);
        emit FeesSwept(treasury, amount);
    }

    // -------------------------------------------------------------------------
    // Auction lifecycle
    // -------------------------------------------------------------------------

    /// @inheritdoc IAuctionBettingHouse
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
    ) external onlyOperator whenNotPaused nonReentrant returns (uint256 auctionId) {
        if (nft == address(0)) revert ZeroAddress();
        if (reservePrice == 0) revert InvalidReserve();
        if (duration < MIN_DURATION || duration > MAX_DURATION) revert InvalidDuration();
        if (minIncrementBps == 0 || minIncrementBps > 5_000) revert InvalidIncrement();
        if (bettingCutoff == 0 || bettingCutoff >= duration) revert InvalidTimes();
        if (extensionWindow > duration) revert InvalidTimes();
        if (maxExtensions > 0 && (extensionWindow == 0 || extensionDuration == 0)) revert InvalidTimes();

        uint64 start = startTime == 0 ? uint64(block.timestamp) : startTime;
        if (start < block.timestamp) revert InvalidTimes();
        uint64 end = start + duration;
        uint64 bettingClose = end - bettingCutoff;

        IERC721 token = IERC721(nft);
        if (token.ownerOf(tokenId) != msg.sender) revert NotSeller();
        token.safeTransferFrom(msg.sender, address(this), tokenId);

        auctionId = ++auctionCount;
        Auction storage auction = _auctions[auctionId];
        auction.id = auctionId;
        auction.nft = nft;
        auction.tokenId = tokenId;
        auction.seller = msg.sender;
        auction.reservePrice = reservePrice;
        auction.minIncrementBps = minIncrementBps;
        auction.startTime = start;
        auction.endTime = end;
        auction.originalEndTime = end;
        auction.bettingCloseTime = bettingClose;
        auction.extensionWindow = extensionWindow;
        auction.extensionDuration = extensionDuration;
        auction.maxExtensions = maxExtensions;
        auction.status = start > block.timestamp ? AuctionStatus.Scheduled : AuctionStatus.Live;
        auction.metadataURI = metadataURI;

        emit AuctionCreated(auctionId, nft, tokenId, msg.sender, reservePrice, start, end);

        uint256 resolvedPriceLine = priceLine == 0 ? reservePrice * 2 : priceLine;
        uint256 resolvedBidLine = bidCountLine == 0 ? 5 : bidCountLine;

        _openMarket(auctionId, MarketKind.ReserveMet, 0, bettingClose, 2);
        _openMarket(auctionId, MarketKind.PriceOverUnder, resolvedPriceLine, bettingClose, 2);
        _openMarket(auctionId, MarketKind.BidCountOverUnder, resolvedBidLine, bettingClose, 2);
        _openMarket(auctionId, MarketKind.HammerBand, 0, bettingClose, 4);
    }

    /// @inheritdoc IAuctionBettingHouse
    function bid(uint256 auctionId) external payable nonReentrant whenNotPaused {
        Auction storage auction = _requireAuction(auctionId);
        _refreshLive(auction);

        if (auction.status != AuctionStatus.Live) revert AuctionNotOpen();
        if (block.timestamp < auction.startTime || block.timestamp >= auction.endTime) {
            revert BiddingClosed();
        }

        uint256 required = MarketMath.minNextBid(
            auction.highestBid,
            auction.reservePrice,
            auction.minIncrementBps
        );
        if (msg.value < required) revert BidTooLow(required);

        address previousBidder = auction.highestBidder;
        uint256 previousBid = auction.highestBid;

        auction.highestBidder = msg.sender;
        auction.highestBid = msg.value;
        auction.bidCount += 1;
        if (!hasBid[auctionId][msg.sender]) {
            hasBid[auctionId][msg.sender] = true;
            auction.uniqueBidders += 1;
        }

        if (previousBidder != address(0)) {
            pendingReturns[previousBidder] += previousBid;
        }

        _maybeExtend(auction);

        emit BidPlaced(auctionId, msg.sender, msg.value, auction.endTime, auction.bidCount);
    }

    /// @inheritdoc IAuctionBettingHouse
    function placeBet(uint256 marketId, uint8 outcome) external payable nonReentrant whenNotPaused {
        Market storage market = _requireMarket(marketId);
        Auction storage auction = _requireAuction(market.auctionId);
        _refreshLive(auction);

        if (market.settled || market.voided) revert BettingClosed();
        if (auction.status != AuctionStatus.Live && auction.status != AuctionStatus.Scheduled) {
            revert BettingClosed();
        }
        if (block.timestamp >= market.closeTime) revert BettingClosed();
        if (outcome >= market.outcomeCount) revert InvalidOutcome();
        if (msg.value < minBet || msg.value > maxBet) revert BetOutOfRange();

        stakes[marketId][msg.sender][outcome] += msg.value;
        outcomePools[marketId][outcome] += msg.value;
        market.totalPool += msg.value;

        emit BetPlaced(
            marketId,
            market.auctionId,
            msg.sender,
            outcome,
            msg.value,
            outcomePools[marketId][outcome],
            market.totalPool
        );
    }

    /// @inheritdoc IAuctionBettingHouse
    function settleAuction(uint256 auctionId) external nonReentrant {
        Auction storage auction = _requireAuction(auctionId);
        if (
            auction.status == AuctionStatus.SettledSold || auction.status == AuctionStatus.SettledUnsold
                || auction.status == AuctionStatus.Cancelled
        ) {
            revert AuctionAlreadySettled();
        }
        if (block.timestamp < auction.endTime) revert AuctionNotEnded();

        bool sold = auction.highestBidder != address(0) && auction.highestBid >= auction.reservePrice;
        uint256 fee;
        uint256 proceeds;

        if (sold) {
            fee = (auction.highestBid * auctionFeeBps) / BPS;
            proceeds = auction.highestBid - fee;
            accruedFees += fee;
            pendingReturns[auction.seller] += proceeds;
            auction.status = AuctionStatus.SettledSold;
            emit SellerCredited(auctionId, auction.seller, proceeds);
        } else {
            if (auction.highestBidder != address(0)) {
                pendingReturns[auction.highestBidder] += auction.highestBid;
            }
            auction.status = AuctionStatus.SettledUnsold;
        }

        emit AuctionSettled(
            auctionId,
            auction.status,
            sold ? auction.highestBidder : address(0),
            sold ? auction.highestBid : 0,
            proceeds,
            fee
        );

        _settleMarkets(auction, sold);
    }

    /// @inheritdoc IAuctionBettingHouse
    function cancelAuction(uint256 auctionId) external onlyOperator nonReentrant {
        Auction storage auction = _requireAuction(auctionId);
        if (auction.bidCount != 0) revert CancelNotAllowed();
        if (
            auction.status == AuctionStatus.SettledSold || auction.status == AuctionStatus.SettledUnsold
                || auction.status == AuctionStatus.Cancelled
        ) {
            revert AuctionAlreadySettled();
        }

        auction.status = AuctionStatus.Cancelled;
        _voidMarkets(auctionId);
        emit AuctionCancelled(auctionId);
    }

    /// @inheritdoc IAuctionBettingHouse
    function emergencyCancel(uint256 auctionId) external onlyOwner nonReentrant {
        Auction storage auction = _requireAuction(auctionId);
        if (
            auction.status == AuctionStatus.SettledSold || auction.status == AuctionStatus.SettledUnsold
                || auction.status == AuctionStatus.Cancelled
        ) {
            revert AuctionAlreadySettled();
        }

        if (auction.highestBidder != address(0)) {
            pendingReturns[auction.highestBidder] += auction.highestBid;
            auction.highestBidder = address(0);
            auction.highestBid = 0;
        }

        auction.status = AuctionStatus.Cancelled;
        _voidMarkets(auctionId);
        emit AuctionCancelled(auctionId);
    }

    // -------------------------------------------------------------------------
    // Claims
    // -------------------------------------------------------------------------

    /// @inheritdoc IAuctionBettingHouse
    function claimNft(uint256 auctionId) external nonReentrant {
        Auction storage auction = _requireAuction(auctionId);
        if (auction.status != AuctionStatus.SettledSold) revert WrongNftStatus();
        if (auction.nftClaimed) revert NftAlreadyClaimed();
        if (msg.sender != auction.highestBidder) revert NotWinner();

        auction.nftClaimed = true;
        IERC721(auction.nft).safeTransferFrom(address(this), msg.sender, auction.tokenId);
        emit NftClaimed(auctionId, msg.sender, auction.nft, auction.tokenId);
    }

    /// @inheritdoc IAuctionBettingHouse
    function reclaimNft(uint256 auctionId) external nonReentrant {
        Auction storage auction = _requireAuction(auctionId);
        if (
            auction.status != AuctionStatus.SettledUnsold && auction.status != AuctionStatus.Cancelled
        ) {
            revert WrongNftStatus();
        }
        if (auction.nftClaimed) revert NftAlreadyClaimed();
        if (msg.sender != auction.seller) revert NotSeller();

        auction.nftClaimed = true;
        IERC721(auction.nft).safeTransferFrom(address(this), msg.sender, auction.tokenId);
        emit NftClaimed(auctionId, msg.sender, auction.nft, auction.tokenId);
    }

    /// @inheritdoc IAuctionBettingHouse
    function claimBet(uint256 marketId) external nonReentrant {
        Market storage market = _requireMarket(marketId);
        if (!market.settled) revert MarketNotSettled();
        if (betClaimed[marketId][msg.sender]) revert AlreadyClaimed();

        uint256 payout;
        if (market.voided) {
            for (uint8 i = 0; i < market.outcomeCount; ++i) {
                payout += stakes[marketId][msg.sender][i];
            }
        } else {
            uint256 stake = stakes[marketId][msg.sender][market.winningOutcome];
            if (stake == 0) revert NoStake();
            uint256 winningPool = outcomePools[marketId][market.winningOutcome];
            uint256 rake = MarketMath.rakeAmount(market.totalPool, bettingRakeBps);
            uint256 distributable = market.totalPool - rake;
            payout = MarketMath.payout(stake, winningPool, distributable);
        }

        if (payout == 0) revert NoStake();
        betClaimed[marketId][msg.sender] = true;
        pendingReturns[msg.sender] += payout;
        emit BetClaimed(marketId, msg.sender, payout);
    }

    /// @inheritdoc IAuctionBettingHouse
    function withdraw() external nonReentrant {
        uint256 amount = pendingReturns[msg.sender];
        if (amount == 0) revert NothingToWithdraw();
        pendingReturns[msg.sender] = 0;
        _sendValue(msg.sender, amount);
        emit Withdrawn(msg.sender, amount);
    }

    // -------------------------------------------------------------------------
    // Views
    // -------------------------------------------------------------------------

    function getAuction(uint256 auctionId) external view returns (Auction memory) {
        return _requireAuctionView(auctionId);
    }

    function getMarket(uint256 marketId) external view returns (Market memory) {
        if (marketId == 0 || marketId > marketCount) revert MarketNotFound();
        return _markets[marketId];
    }

    function getAuctionMarkets(uint256 auctionId) external view returns (uint256[] memory) {
        _requireAuctionView(auctionId);
        return _auctionMarkets[auctionId];
    }

    function getAuctions(uint256 offset, uint256 limit) external view returns (Auction[] memory page) {
        if (offset >= auctionCount || limit == 0) {
            return new Auction[](0);
        }
        uint256 remaining = auctionCount - offset;
        uint256 size = remaining < limit ? remaining : limit;
        page = new Auction[](size);
        for (uint256 i = 0; i < size; ++i) {
            page[i] = _auctions[offset + i + 1];
        }
    }

    function previewNextBid(uint256 auctionId) external view returns (uint256) {
        Auction memory auction = _requireAuctionView(auctionId);
        return MarketMath.minNextBid(auction.highestBid, auction.reservePrice, auction.minIncrementBps);
    }

    function impliedOddsBps(uint256 marketId, uint8 outcome) external view returns (uint256) {
        Market memory market = _markets[marketId];
        if (market.id == 0) revert MarketNotFound();
        if (outcome >= market.outcomeCount) revert InvalidOutcome();
        uint256 pool = outcomePools[marketId][outcome];
        if (pool == 0 || market.totalPool == 0) {
            return 0;
        }
        uint256 rake = MarketMath.rakeAmount(market.totalPool, bettingRakeBps);
        uint256 distributable = market.totalPool - rake;
        return (distributable * BPS) / pool;
    }

    function userStake(uint256 marketId, address account, uint8 outcome) external view returns (uint256) {
        return stakes[marketId][account][outcome];
    }

    function onERC721Received(address, address, uint256, bytes calldata)
        external
        pure
        returns (bytes4)
    {
        return IERC721Receiver.onERC721Received.selector;
    }

    receive() external payable {
        revert UnsafeRecipient();
    }

    // -------------------------------------------------------------------------
    // Internal
    // -------------------------------------------------------------------------

    function _openMarket(
        uint256 auctionId,
        MarketKind kind,
        uint256 line,
        uint64 closeTime,
        uint8 outcomeCount
    ) internal {
        uint256 marketId = ++marketCount;
        Market storage market = _markets[marketId];
        market.id = marketId;
        market.auctionId = auctionId;
        market.kind = kind;
        market.line = line;
        market.closeTime = closeTime;
        market.outcomeCount = outcomeCount;
        _auctionMarkets[auctionId].push(marketId);
        emit MarketCreated(marketId, auctionId, kind, line, outcomeCount);
    }

    function _settleMarkets(Auction storage auction, bool sold) internal {
        uint256[] storage ids = _auctionMarkets[auction.id];
        uint256 hammer = sold ? auction.highestBid : 0;

        for (uint256 i = 0; i < ids.length; ++i) {
            Market storage market = _markets[ids[i]];
            uint8 winning;
            if (market.kind == MarketKind.ReserveMet) {
                winning = sold ? 1 : 0;
            } else if (market.kind == MarketKind.PriceOverUnder) {
                winning = MarketMath.overUnder(hammer, market.line);
            } else if (market.kind == MarketKind.BidCountOverUnder) {
                winning = MarketMath.overUnder(auction.bidCount, market.line);
            } else {
                winning = MarketMath.hammerBand(hammer, auction.reservePrice, sold);
            }

            uint256 winningPool = outcomePools[market.id][winning];
            bool voided = market.totalPool == 0 || winningPool == 0;
            uint256 rake;
            if (!voided) {
                rake = MarketMath.rakeAmount(market.totalPool, bettingRakeBps);
                accruedFees += rake;
            }

            market.winningOutcome = winning;
            market.settled = true;
            market.voided = voided;
            emit MarketSettled(market.id, auction.id, winning, voided, rake);
        }
    }

    function _voidMarkets(uint256 auctionId) internal {
        uint256[] storage ids = _auctionMarkets[auctionId];
        for (uint256 i = 0; i < ids.length; ++i) {
            Market storage market = _markets[ids[i]];
            if (!market.settled) {
                market.settled = true;
                market.voided = true;
                emit MarketSettled(market.id, auctionId, 0, true, 0);
            }
        }
    }

    function _maybeExtend(Auction storage auction) internal {
        if (auction.maxExtensions == 0 || auction.extensionsUsed >= auction.maxExtensions) {
            return;
        }
        if (auction.endTime - uint64(block.timestamp) > auction.extensionWindow) {
            return;
        }
        auction.endTime += auction.extensionDuration;
        auction.extensionsUsed += 1;
        emit AuctionExtended(auction.id, auction.endTime, auction.extensionsUsed);
    }

    function _refreshLive(Auction storage auction) internal {
        if (auction.status == AuctionStatus.Scheduled && block.timestamp >= auction.startTime) {
            auction.status = AuctionStatus.Live;
        }
    }

    function _requireAuction(uint256 auctionId) internal view returns (Auction storage auction) {
        auction = _auctions[auctionId];
        if (auction.id == 0) revert AuctionNotFound();
    }

    function _requireAuctionView(uint256 auctionId) internal view returns (Auction memory auction) {
        auction = _auctions[auctionId];
        if (auction.id == 0) revert AuctionNotFound();
    }

    function _requireMarket(uint256 marketId) internal view returns (Market storage market) {
        market = _markets[marketId];
        if (market.id == 0) revert MarketNotFound();
    }

    function _sendValue(address to, uint256 amount) internal {
        (bool ok,) = to.call{value: amount}("");
        if (!ok) revert TransferFailed();
    }
}
