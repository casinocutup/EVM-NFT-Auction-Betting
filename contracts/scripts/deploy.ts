import { ethers, network } from "hardhat";
import * as fs from "fs";
import * as path from "path";

const DEFAULTS = {
  auctionFeeBps: 250,
  bettingRakeBps: 500,
  minBet: ethers.parseEther("0.001"),
  maxBet: ethers.parseEther("50"),
};

async function main() {
  const [deployer] = await ethers.getSigners();
  const treasury = process.env.TREASURY_ADDRESS || deployer.address;

  console.log(`Network:  ${network.name}`);
  console.log(`Deployer: ${deployer.address}`);
  console.log(`Treasury: ${treasury}`);

  const prize = await ethers.deployContract("PrizeNFT", [deployer.address]);
  await prize.waitForDeployment();
  const prizeAddress = await prize.getAddress();

  const house = await ethers.deployContract("AuctionBettingHouse", [
    deployer.address,
    treasury,
    DEFAULTS.auctionFeeBps,
    DEFAULTS.bettingRakeBps,
    DEFAULTS.minBet,
    DEFAULTS.maxBet,
  ]);
  await house.waitForDeployment();
  const houseAddress = await house.getAddress();

  await (await prize.setMinter(deployer.address, true)).wait();

  const deployment = {
    network: network.name,
    chainId: Number((await ethers.provider.getNetwork()).chainId),
    deployer: deployer.address,
    treasury,
    prizeNFT: prizeAddress,
    auctionBettingHouse: houseAddress,
    fees: {
      auctionFeeBps: DEFAULTS.auctionFeeBps,
      bettingRakeBps: DEFAULTS.bettingRakeBps,
    },
    deployedAt: new Date().toISOString(),
  };

  const deploymentsDir = path.join(__dirname, "..", "deployments");
  fs.mkdirSync(deploymentsDir, { recursive: true });
  const outFile = path.join(deploymentsDir, `${network.name}.json`);
  fs.writeFileSync(outFile, JSON.stringify(deployment, null, 2));

  const frontendFile = path.join(__dirname, "..", "..", "frontend", "lib", "deployments.json");
  fs.mkdirSync(path.dirname(frontendFile), { recursive: true });
  let frontendDeployments: Record<string, unknown> = {};
  if (fs.existsSync(frontendFile)) {
    frontendDeployments = JSON.parse(fs.readFileSync(frontendFile, "utf8"));
  }
  frontendDeployments[String(deployment.chainId)] = deployment;
  fs.writeFileSync(frontendFile, JSON.stringify(frontendDeployments, null, 2));

  console.log(`PrizeNFT:             ${prizeAddress}`);
  console.log(`AuctionBettingHouse:  ${houseAddress}`);
  console.log(`Wrote ${outFile}`);
}

main().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});
