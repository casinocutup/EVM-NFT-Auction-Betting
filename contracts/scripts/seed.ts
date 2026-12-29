import { ethers, network } from "hardhat";
import * as fs from "fs";
import * as path from "path";

const PRIZES = [
  {
    uri: "ipfs://casino-demo/prize-gold-chip",
    metadataURI: "Gold Chip Genesis",
    reserve: "0.25",
    duration: 2 * 60 * 60,
  },
  {
    uri: "ipfs://casino-demo/prize-neon-crown",
    metadataURI: "Neon Crown Relic",
    reserve: "0.5",
    duration: 4 * 60 * 60,
  },
  {
    uri: "ipfs://casino-demo/prize-midnight-ace",
    metadataURI: "Midnight Ace",
    reserve: "1.0",
    duration: 6 * 60 * 60,
  },
];

async function main() {
  const deploymentPath = path.join(__dirname, "..", "deployments", `${network.name}.json`);
  if (!fs.existsSync(deploymentPath)) {
    throw new Error(`Missing deployment file: ${deploymentPath}. Run deploy first.`);
  }

  const deployment = JSON.parse(fs.readFileSync(deploymentPath, "utf8"));
  const [operator] = await ethers.getSigners();
  const prize = await ethers.getContractAt("PrizeNFT", deployment.prizeNFT);
  const house = await ethers.getContractAt("AuctionBettingHouse", deployment.auctionBettingHouse);

  for (const item of PRIZES) {
    const mintTx = await prize.mint(operator.address, item.uri);
    await mintTx.wait();
    const tokenId = (await prize.nextTokenId()) - 1n;
    await (await prize.approve(deployment.auctionBettingHouse, tokenId)).wait();

    const tx = await house.createAuction(
      deployment.prizeNFT,
      tokenId,
      ethers.parseEther(item.reserve),
      500,
      0,
      item.duration,
      10 * 60,
      5 * 60,
      5 * 60,
      3,
      0,
      0,
      item.metadataURI,
    );
    await tx.wait();
    console.log(`Listed auction for token ${tokenId} (${item.metadataURI})`);
  }
}

main().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});
