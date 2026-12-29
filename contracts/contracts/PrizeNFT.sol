// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import {ERC721URIStorage} from "@openzeppelin/contracts/token/ERC721/extensions/ERC721URIStorage.sol";
import {Ownable2Step, Ownable} from "@openzeppelin/contracts/access/Ownable2Step.sol";

/// @title PrizeNFT
/// @notice House-issued ERC-721 prizes that can be listed into AuctionBettingHouse.
contract PrizeNFT is ERC721URIStorage, Ownable2Step {
    uint256 public nextTokenId = 1;
    mapping(address => bool) public minters;

    error NotMinter();
    error ZeroAddress();
    error EmptyURI();

    event MinterUpdated(address indexed minter, bool allowed);
    event PrizeMinted(uint256 indexed tokenId, address indexed to, string uri);

    constructor(address initialOwner)
        ERC721("Auction Prize", "PRIZE")
        Ownable(initialOwner)
    {}

    modifier onlyMinter() {
        if (!minters[msg.sender] && msg.sender != owner()) revert NotMinter();
        _;
    }

    function setMinter(address minter, bool allowed) external onlyOwner {
        if (minter == address(0)) revert ZeroAddress();
        minters[minter] = allowed;
        emit MinterUpdated(minter, allowed);
    }

    function mint(address to, string calldata uri) external onlyMinter returns (uint256 tokenId) {
        if (to == address(0)) revert ZeroAddress();
        if (bytes(uri).length == 0) revert EmptyURI();

        tokenId = nextTokenId++;
        _safeMint(to, tokenId);
        _setTokenURI(tokenId, uri);
        emit PrizeMinted(tokenId, to, uri);
    }

    function mintBatch(address to, string[] calldata uris)
        external
        onlyMinter
        returns (uint256[] memory tokenIds)
    {
        if (to == address(0)) revert ZeroAddress();
        uint256 length = uris.length;
        tokenIds = new uint256[](length);
        for (uint256 i = 0; i < length; ++i) {
            if (bytes(uris[i]).length == 0) revert EmptyURI();
            uint256 tokenId = nextTokenId++;
            _safeMint(to, tokenId);
            _setTokenURI(tokenId, uris[i]);
            tokenIds[i] = tokenId;
            emit PrizeMinted(tokenId, to, uris[i]);
        }
    }

    function tokenURI(uint256 tokenId)
        public
        view
        override(ERC721URIStorage)
        returns (string memory)
    {
        return super.tokenURI(tokenId);
    }

    function supportsInterface(bytes4 interfaceId)
        public
        view
        override(ERC721URIStorage)
        returns (bool)
    {
        return super.supportsInterface(interfaceId);
    }
}
