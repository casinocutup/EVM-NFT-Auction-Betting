import * as fs from "fs";
import * as path from "path";

const ARTIFACTS = [
  {
    name: "AuctionBettingHouse",
    source: path.join(__dirname, "..", "artifacts", "contracts", "AuctionBettingHouse.sol", "AuctionBettingHouse.json"),
  },
  {
    name: "PrizeNFT",
    source: path.join(__dirname, "..", "artifacts", "contracts", "PrizeNFT.sol", "PrizeNFT.json"),
  },
];

function main() {
  const outDir = path.join(__dirname, "..", "..", "frontend", "lib", "abi");
  fs.mkdirSync(outDir, { recursive: true });

  for (const artifact of ARTIFACTS) {
    if (!fs.existsSync(artifact.source)) {
      throw new Error(`Missing artifact ${artifact.source}. Compile contracts first.`);
    }
    const json = JSON.parse(fs.readFileSync(artifact.source, "utf8"));
    const dest = path.join(outDir, `${artifact.name}.json`);
    fs.writeFileSync(dest, JSON.stringify(json.abi, null, 2));
    console.log(`Exported ${artifact.name} ABI -> ${dest}`);
  }
}

main();
