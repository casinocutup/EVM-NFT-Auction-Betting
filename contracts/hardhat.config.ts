import { HardhatUserConfig } from "hardhat/config";
import "@nomicfoundation/hardhat-toolbox";

const sepoliaRpc = process.env.SEPOLIA_RPC_URL || "";
const mainnetRpc = process.env.MAINNET_RPC_URL || "";
const deployerKey = process.env.DEPLOYER_PRIVATE_KEY || "";
const etherscanKey = process.env.ETHERSCAN_API_KEY || "";

const accounts = deployerKey ? [deployerKey] : [];

const config: HardhatUserConfig = {
  solidity: {
    version: "0.8.24",
    settings: {
      optimizer: {
        enabled: true,
        runs: 200,
      },
      viaIR: false,
      evmVersion: "cancun",
    },
  },
  networks: {
    hardhat: {
      chainId: 31337,
    },
    localhost: {
      url: process.env.LOCALHOST_RPC_URL || "http://127.0.0.1:8545",
      chainId: 31337,
    },
    sepolia: {
      url: sepoliaRpc,
      accounts,
      chainId: 11155111,
    },
    mainnet: {
      url: mainnetRpc,
      accounts,
      chainId: 1,
    },
  },
  etherscan: {
    apiKey: etherscanKey,
  },
  gasReporter: {
    enabled: process.env.REPORT_GAS === "true",
    currency: "USD",
  },
  mocha: {
    timeout: 120_000,
  },
  paths: {
    sources: "./contracts",
    tests: "./test",
    cache: "./cache",
    artifacts: "./artifacts",
  },
  typechain: {
    outDir: "typechain-types",
    target: "ethers-v6",
  },
};

export default config;
