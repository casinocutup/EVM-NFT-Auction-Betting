import { expect } from "chai";
import { ethers } from "hardhat";
import { time, loadFixture } from "@nomicfoundation/hardhat-network-helpers";
import { AuctionBettingHouse, PrizeNFT } from "../typechain-types";
import { HardhatEthersSigner } from "@nomicfoundation/hardhat-ethers/signers";

const AUCTION_FEE_BPS = 250n;
const BETTING_RAKE_BPS = 500n;
const MIN_BET = ethers.parseEther("0.001");
const MAX_BET = ethers.parseEther("50");
const RESERVE = ethers.parseEther("1");
const DURATION = 60 * 60;
const CUTOFF = 10 * 60;
const EXT_WINDOW = 5 * 60;
const EXT_DURATION = 5 * 60;

enum Status {
  None,
  Scheduled,
  Live,
  SettledSold,
  SettledUnsold,
  Cancelled,
}

describe("AuctionBettingHouse", () => {
  async function deployFixture() {
    const [owner, operator, bidderA, bidderB, bettorA, bettorB, treasury, stranger] =
      await ethers.getSigners();

    const prizeFactory = await ethers.getContractFactory("PrizeNFT");
    const prize = (await prizeFactory.deploy(owner.address)) as unknown as PrizeNFT;
    await prize.waitForDeployment();

    const houseFactory = await ethers.getContractFactory("AuctionBettingHouse");
    const house = (await houseFactory.deploy(
      owner.address,
      treasury.address,
      AUCTION_FEE_BPS,
      BETTING_RAKE_BPS,
      MIN_BET,
      MAX_BET,
    )) as unknown as AuctionBettingHouse;
    await house.waitForDeployment();

    await prize.setMinter(operator.address, true);
    await house.setOperator(operator.address, true);

    return { house, prize, owner, operator, bidderA, bidderB, bettorA, bettorB, treasury, stranger };
  }

  async function mintAndApprove(
    prize: PrizeNFT,
    house: AuctionBettingHouse,
    operator: HardhatEthersSigner,
    uri = "ipfs://prize/1",
  ) {
    const tx = await prize.connect(operator).mint(operator.address, uri);
    const receipt = await tx.wait();
    const tokenId = await prize.nextTokenId() - 1n;
    await prize.connect(operator).approve(await house.getAddress(), tokenId);
    return { tokenId, receipt };
  }

  async function createLiveAuction(
    prize: PrizeNFT,
    house: AuctionBettingHouse,
    operator: HardhatEthersSigner,
  ) {
    const { tokenId } = await mintAndApprove(prize, house, operator);
    await house.connect(operator).createAuction(
      await prize.getAddress(),
      tokenId,
      RESERVE,
      500,
      0,
      DURATION,
      CUTOFF,
      EXT_WINDOW,
      EXT_DURATION,
      3,
      0,
      0,
      "ipfs://auction/1",
    );
    return { auctionId: 1n, tokenId };
  }

  describe("PrizeNFT", () => {
    it("mints sequential prizes to the operator", async () => {
      const { prize, operator } = await loadFixture(deployFixture);
      await prize.connect(operator).mint(operator.address, "ipfs://a");
      await prize.connect(operator).mint(operator.address, "ipfs://b");
      expect(await prize.ownerOf(1)).to.equal(operator.address);
      expect(await prize.tokenURI(2)).to.equal("ipfs://b");
    });

    it("rejects minting from a non-minter", async () => {
      const { prize, stranger } = await loadFixture(deployFixture);
      await expect(prize.connect(stranger).mint(stranger.address, "ipfs://x")).to.be.revertedWithCustomError(
        prize,
        "NotMinter",
      );
    });
  });

  describe("auction listing", () => {
    it("escrows the NFT and opens four markets", async () => {
      const { house, prize, operator } = await loadFixture(deployFixture);
      const { tokenId } = await createLiveAuction(prize, house, operator);

      expect(await prize.ownerOf(tokenId)).to.equal(await house.getAddress());
      const auction = await house.getAuction(1);
      expect(auction.status).to.equal(Status.Live);
      expect(auction.reservePrice).to.equal(RESERVE);

      const markets = await house.getAuctionMarkets(1);
      expect(markets.length).to.equal(4);
      expect(await house.marketCount()).to.equal(4);
    });

    it("rejects listings from non-operators", async () => {
      const { house, prize, operator, stranger } = await loadFixture(deployFixture);
      await prize.connect(operator).mint(stranger.address, "ipfs://x");
      await prize.connect(stranger).approve(await house.getAddress(), 1);
      await expect(
        house.connect(stranger).createAuction(
          await prize.getAddress(),
          1,
          RESERVE,
          500,
          0,
          DURATION,
          CUTOFF,
          EXT_WINDOW,
          EXT_DURATION,
          3,
          0,
          0,
          "",
        ),
      ).to.be.revertedWithCustomError(house, "NotOperator");
    });
  });

  describe("bidding", () => {
    it("accepts a reserve bid and refunds the previous bidder via pull payment", async () => {
      const { house, prize, operator, bidderA, bidderB } = await loadFixture(deployFixture);
      await createLiveAuction(prize, house, operator);

      await house.connect(bidderA).bid(1, { value: RESERVE });
      const next = await house.previewNextBid(1);
      expect(next).to.equal(RESERVE + (RESERVE * 500n) / 10_000n);

      await house.connect(bidderB).bid(1, { value: next });
      expect(await house.pendingReturns(bidderA.address)).to.equal(RESERVE);

      const before = await ethers.provider.getBalance(bidderA.address);
      const tx = await house.connect(bidderA).withdraw();
      const receipt = await tx.wait();
      const gas = receipt!.gasUsed * receipt!.gasPrice;
      const after = await ethers.provider.getBalance(bidderA.address);
      expect(after + gas - before).to.equal(RESERVE);
    });

    it("rejects a bid below the minimum increment", async () => {
      const { house, prize, operator, bidderA } = await loadFixture(deployFixture);
      await createLiveAuction(prize, house, operator);
      await expect(house.connect(bidderA).bid(1, { value: RESERVE - 1n })).to.be.revertedWithCustomError(
        house,
        "BidTooLow",
      );
    });

    it("extends the clock when a bid lands inside the anti-snipe window", async () => {
      const { house, prize, operator, bidderA } = await loadFixture(deployFixture);
      await createLiveAuction(prize, house, operator);

      const auction = await house.getAuction(1);
      await time.increaseTo(Number(auction.endTime) - 60);
      await house.connect(bidderA).bid(1, { value: RESERVE });

      const updated = await house.getAuction(1);
      expect(updated.extensionsUsed).to.equal(1);
      expect(updated.endTime).to.equal(auction.endTime + BigInt(EXT_DURATION));
    });
  });

  describe("settlement", () => {
    it("settles a sold auction, credits the seller, and lets the winner claim the NFT", async () => {
      const { house, prize, operator, bidderA } = await loadFixture(deployFixture);
      const { tokenId } = await createLiveAuction(prize, house, operator);

      await house.connect(bidderA).bid(1, { value: RESERVE });
      const auction = await house.getAuction(1);
      await time.increaseTo(Number(auction.endTime) + 1);

      await house.settleAuction(1);
      const settled = await house.getAuction(1);
      expect(settled.status).to.equal(Status.SettledSold);

      const fee = (RESERVE * AUCTION_FEE_BPS) / 10_000n;
      expect(await house.pendingReturns(operator.address)).to.equal(RESERVE - fee);
      expect(await house.accruedFees()).to.equal(fee);

      await house.connect(bidderA).claimNft(1);
      expect(await prize.ownerOf(tokenId)).to.equal(bidderA.address);
    });

    it("returns the NFT path to the seller when the reserve is missed", async () => {
      const { house, prize, operator } = await loadFixture(deployFixture);
      const { tokenId } = await createLiveAuction(prize, house, operator);
      const auction = await house.getAuction(1);
      await time.increaseTo(Number(auction.endTime) + 1);

      await house.settleAuction(1);
      expect((await house.getAuction(1)).status).to.equal(Status.SettledUnsold);

      await house.connect(operator).reclaimNft(1);
      expect(await prize.ownerOf(tokenId)).to.equal(operator.address);
    });
  });

  describe("betting pools", () => {
    it("pays the winning side parimutuel odds after rake", async () => {
      const { house, prize, operator, bidderA, bettorA, bettorB } = await loadFixture(deployFixture);
      await createLiveAuction(prize, house, operator);

      const reserveMarket = 1n;
      const yes = 1;
      const no = 0;
      const stakeA = ethers.parseEther("1");
      const stakeB = ethers.parseEther("3");

      await house.connect(bettorA).placeBet(reserveMarket, yes, { value: stakeA });
      await house.connect(bettorB).placeBet(reserveMarket, no, { value: stakeB });
      await house.connect(bidderA).bid(1, { value: RESERVE });

      const auction = await house.getAuction(1);
      await time.increaseTo(Number(auction.endTime) + 1);
      await house.settleAuction(1);

      const market = await house.getMarket(reserveMarket);
      expect(market.settled).to.equal(true);
      expect(market.voided).to.equal(false);
      expect(market.winningOutcome).to.equal(yes);

      await house.connect(bettorA).claimBet(reserveMarket);
      const total = stakeA + stakeB;
      const rake = (total * BETTING_RAKE_BPS) / 10_000n;
      const expected = ((stakeA * (total - rake)) / stakeA);
      expect(await house.pendingReturns(bettorA.address)).to.equal(expected);

      await expect(house.connect(bettorB).claimBet(reserveMarket)).to.be.revertedWithCustomError(
        house,
        "NoStake",
      );
    });

    it("voids a market and refunds every stake when nobody backed the winner", async () => {
      const { house, prize, operator, bettorA } = await loadFixture(deployFixture);
      await createLiveAuction(prize, house, operator);

      const reserveMarket = 1n;
      const stake = ethers.parseEther("0.2");
      await house.connect(bettorA).placeBet(reserveMarket, 1, { value: stake });

      const auction = await house.getAuction(1);
      await time.increaseTo(Number(auction.endTime) + 1);
      await house.settleAuction(1);

      const market = await house.getMarket(reserveMarket);
      expect(market.voided).to.equal(true);

      await house.connect(bettorA).claimBet(reserveMarket);
      expect(await house.pendingReturns(bettorA.address)).to.equal(stake);
    });

    it("closes betting at the cutoff even if the auction later extends", async () => {
      const { house, prize, operator, bidderA, bettorA } = await loadFixture(deployFixture);
      await createLiveAuction(prize, house, operator);
      const auction = await house.getAuction(1);

      await time.increaseTo(Number(auction.bettingCloseTime));
      await expect(
        house.connect(bettorA).placeBet(1, 1, { value: MIN_BET }),
      ).to.be.revertedWithCustomError(house, "BettingClosed");

      await time.increaseTo(Number(auction.endTime) - 30);
      await house.connect(bidderA).bid(1, { value: RESERVE });
      const extended = await house.getAuction(1);
      expect(extended.endTime).to.be.gt(auction.endTime);

      await expect(
        house.connect(bettorA).placeBet(1, 1, { value: MIN_BET }),
      ).to.be.revertedWithCustomError(house, "BettingClosed");
    });
  });

  describe("admin and safety", () => {
    it("cancels an untouched auction and refunds bettors", async () => {
      const { house, prize, operator, bettorA } = await loadFixture(deployFixture);
      await createLiveAuction(prize, house, operator);
      const stake = ethers.parseEther("0.05");
      await house.connect(bettorA).placeBet(1, 0, { value: stake });

      await house.connect(operator).cancelAuction(1);
      expect((await house.getAuction(1)).status).to.equal(Status.Cancelled);

      await house.connect(bettorA).claimBet(1);
      expect(await house.pendingReturns(bettorA.address)).to.equal(stake);

      await house.connect(operator).reclaimNft(1);
    });

    it("blocks new bids while paused and rejects fee increases above the cap", async () => {
      const { house, prize, operator, bidderA, owner } = await loadFixture(deployFixture);
      await createLiveAuction(prize, house, operator);
      await house.connect(owner).pause();
      await expect(house.connect(bidderA).bid(1, { value: RESERVE })).to.be.revertedWithCustomError(
        house,
        "EnforcedPause",
      );

      await expect(house.connect(owner).setFees(1_001, 500)).to.be.revertedWithCustomError(
        house,
        "InvalidFee",
      );
    });

    it("sweeps accrued auction fees to the treasury", async () => {
      const { house, prize, operator, bidderA, treasury, owner } = await loadFixture(deployFixture);
      await createLiveAuction(prize, house, operator);
      await house.connect(bidderA).bid(1, { value: RESERVE });
      const auction = await house.getAuction(1);
      await time.increaseTo(Number(auction.endTime) + 1);
      await house.settleAuction(1);

      const fee = (RESERVE * AUCTION_FEE_BPS) / 10_000n;
      const before = await ethers.provider.getBalance(treasury.address);
      await house.connect(owner).sweepFees();
      const after = await ethers.provider.getBalance(treasury.address);
      expect(after - before).to.equal(fee);
    });
  });
});
