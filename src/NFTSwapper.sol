// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {IERC20} from "@openzeppelin-contracts-5.5.0/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin-contracts-5.5.0/token/ERC20/utils/SafeERC20.sol";
import {Address} from "@openzeppelin-contracts-5.5.0/utils/Address.sol";
import {ERC165, IERC165} from "@openzeppelin-contracts-5.5.0/utils/introspection/ERC165.sol";
import {Ownable} from "@openzeppelin-contracts-5.5.0/access/Ownable.sol";
import {ReentrancyGuard} from "@openzeppelin-contracts-5.5.0/utils/ReentrancyGuard.sol";
import {IERC721} from "@openzeppelin-contracts-5.5.0/token/ERC721/IERC721.sol";
import {IERC721Receiver} from "@openzeppelin-contracts-5.5.0/token/ERC721/IERC721Receiver.sol";
import {IERC1155} from "@openzeppelin-contracts-5.5.0/token/ERC1155/IERC1155.sol";
import {IERC1155Receiver} from "@openzeppelin-contracts-5.5.0/token/ERC1155/IERC1155Receiver.sol";
import {AffinePermutation} from "./lib/AffinePermutation.sol";

/// @title NFT Swapper
/// @notice Enter NFTs into a pool and see what random asset you get back.
/// @dev Randomness is dependent on a secret salt, the number of entries, and the block timestamp.
///      While this is theoretically susceptible to timing attacks for best outcome for the salt holder,
///      this contract assumes that they will act in good faith. This is a common trade-off, and one made for
///      a simpler design that is operationally secure.
/// @author mpeyfuss
contract NFTSwapper is Ownable, ReentrancyGuard, ERC165, IERC721Receiver, IERC1155Receiver {
    /////////////////////////////////////////////////////////////////////
    /// Types
    /////////////////////////////////////////////////////////////////////

    using SafeERC20 for IERC20;
    using Address for address payable;

    enum NftType {
        ERC721,
        ERC1155
    }

    struct Entry {
        address nftAddress;
        uint256 tokenId;
        NftType nftType;
        bool claimed;
    }

    uint256 public constant CANCELATION_BUFFER = 24 hours;

    /////////////////////////////////////////////////////////////////////
    /// State
    /////////////////////////////////////////////////////////////////////

    bool randomnessRevealed; // Stores if the randomness has been revealed
    bool canceled; // If randomness secret is lost or the owner abandons the contract, there is a way for everyone to get back what they put in
    uint256 public A; // A constant for Affine Permutation
    uint256 public B; // B constant for Affine Permutation
    uint256 public N; // Number of entries
    uint256 public maxEntriesPerUser; // Max entries per user
    uint256 public deadline; // Block time after which entries are no longer permitted.
    bytes32 public saltHash; // Hash of a secret salt to use in randomness seed

    mapping(address => bool) public allowedNftContracts; // Mapping of allowed NFT Contracts
    mapping(address => uint256[]) public userEntries; // Mapping of user entry ids
    mapping(uint256 => Entry) public entries; // Mapping of all entries
    mapping(address => mapping(uint256 => bool)) public erc721TokensEntered; // Mapping of ERC-721 tokens submitted to the contract (used when retreiving stuck nfts)

    /////////////////////////////////////////////////////////////////////
    /// Events
    /////////////////////////////////////////////////////////////////////

    event EthReceived(address indexed donor);
    event Canceled();
    event NftClaimed(address indexed by, address indexed nftContract, uint256 indexed tokenId);
    event NftContractAllowed(address indexed nftContract, bool indexed allowed);
    event NftSubmitted(address indexed user, uint256 indexed userIndex, uint256 indexed entryIndex);
    event RandomnessBlockPicked(address indexed sender, uint256 indexed blockNumber);
    event RandomnessRevealed(uint256 indexed A, uint256 indexed B, uint256 indexed N);

    /////////////////////////////////////////////////////////////////////
    /// Errors
    /////////////////////////////////////////////////////////////////////

    error AlreadyCanceled();
    error ArrayLengthMismatch();
    error CannotCancel();
    error CannotSendToZeroAddress();
    error DeadlinePassed();
    error EntryAlreadyClaimed();
    error ERC721TokenEntered();
    error IncorrectQuantitySent();
    error InvalidSalt();
    error InvalidUserEntryIndex();
    error MaxEntriesReached();
    error NftContractNotAllowed();
    error NoEntriesToClaim();
    error NotCanceled();
    error RandomnessIsRevealed();
    error RandomnessNotRevealed();
    error SentFromZeroAddress();
    error TooEarly();
    error ZeroLengthArray();

    /////////////////////////////////////////////////////////////////////
    /// Constructor
    /////////////////////////////////////////////////////////////////////

    constructor(
        address initOwner,
        uint256 __maxEntriesPerUser,
        uint256 __deadline,
        bytes32 __saltHash,
        address[] memory __allowedNftContracts
    ) Ownable(initOwner) ReentrancyGuard() {
        maxEntriesPerUser = __maxEntriesPerUser;
        if (__deadline <= block.timestamp) revert DeadlinePassed();
        deadline = __deadline;
        saltHash = __saltHash;
        _allowNftContracts(__allowedNftContracts, true);
    }

    /////////////////////////////////////////////////////////////////////
    /// Receive ETH
    /////////////////////////////////////////////////////////////////////

    receive() external payable {
        emit EthReceived(msg.sender);
    }

    /////////////////////////////////////////////////////////////////////
    /// Receive ERC-721 Tokens
    /////////////////////////////////////////////////////////////////////

    function onERC721Received(address, /* operator */ address from, uint256 tokenId, bytes calldata /* data */ )
        external
        nonReentrant
        returns (bytes4)
    {
        // Get nft contract
        address inputNftContract = msg.sender;

        // Verify from is not the zero address
        if (from == address(0)) revert SentFromZeroAddress();

        // Verify the input contract address is allowed
        if (!allowedNftContracts[inputNftContract]) revert NftContractNotAllowed();

        // Verify the deadline hasn't passed
        if (block.timestamp > deadline) revert DeadlinePassed();

        // Verify the user can add another entry
        uint256[] storage userEntryArray = userEntries[from];
        if (userEntryArray.length >= maxEntriesPerUser) revert MaxEntriesReached();

        // Save entry
        uint256 n = ++N;
        entries[n] = Entry({nftAddress: inputNftContract, tokenId: tokenId, nftType: NftType.ERC721, claimed: false});
        userEntryArray.push(n);
        erc721TokensEntered[inputNftContract][tokenId] = true;

        emit NftSubmitted(from, userEntryArray.length - 1, n);

        return IERC721Receiver.onERC721Received.selector;
    }

    /////////////////////////////////////////////////////////////////////
    /// Receive ERC-1155 Tokens
    /////////////////////////////////////////////////////////////////////

    /// @inheritdoc IERC1155Receiver
    function onERC1155Received(
        address, /* operator */
        address from,
        uint256 id,
        uint256 value,
        bytes calldata /* data */
    ) external nonReentrant returns (bytes4) {
        _processERC1155Token(msg.sender, id, value, from);

        return IERC1155Receiver.onERC1155Received.selector;
    }

    /// @inheritdoc IERC1155Receiver
    function onERC1155BatchReceived(
        address, /* operator */
        address from,
        uint256[] calldata ids,
        uint256[] calldata values,
        bytes calldata /* data */
    ) external nonReentrant returns (bytes4) {
        // Verify array lengths match
        if (ids.length != values.length) revert ArrayLengthMismatch();

        // Verify not zero length array
        if (ids.length == 0) revert ZeroLengthArray();

        // Process input tokens
        for (uint256 i = 0; i < ids.length; ++i) {
            _processERC1155Token(msg.sender, ids[i], values[i], from);
        }

        return IERC1155Receiver.onERC1155BatchReceived.selector;
    }

    /// @notice Internal function to process tokens received
    function _processERC1155Token(address inputNftContract, uint256 inputTokenId, uint256 inputAmount, address from)
        internal
    {
        // Verify from is not the zero address
        if (from == address(0)) revert SentFromZeroAddress();

        // Verify the input contract address is allowed
        if (!allowedNftContracts[inputNftContract]) revert NftContractNotAllowed();

        // Verify the input amount is 1
        if (inputAmount != 1) revert IncorrectQuantitySent();

        // Verify the deadline hasn't passed
        if (block.timestamp > deadline) revert DeadlinePassed();

        // Verify the user can add another entry
        uint256[] storage userEntryArray = userEntries[from];
        if (userEntryArray.length >= maxEntriesPerUser) revert MaxEntriesReached();

        // Save entry
        uint256 n = ++N;
        entries[n] =
            Entry({nftAddress: inputNftContract, tokenId: inputTokenId, nftType: NftType.ERC1155, claimed: false});
        userEntryArray.push(n);

        emit NftSubmitted(from, userEntryArray.length - 1, n);
    }

    /////////////////////////////////////////////////////////////////////
    /// Claim Functions
    /////////////////////////////////////////////////////////////////////

    /// @notice Function to reveal the randomness
    /// @dev Can be called by anyone that knows the secret salt
    function revealRandomness(bytes32 salt) external {
        // Verify that the deadline has passed
        if (block.timestamp <= deadline) revert TooEarly();

        // Verify not canceled
        if (canceled) revert AlreadyCanceled();

        // Verify randomness block has been picked
        if (randomnessRevealed) revert RandomnessIsRevealed();

        // Verify secret
        if (keccak256(abi.encodePacked(salt)) != saltHash) revert InvalidSalt();

        // Calculate randomness seed using the salt, number of entries, and block timestamp
        bytes32 seed = keccak256(abi.encodePacked(salt, N, block.timestamp));

        // Calculate A & B
        (A, B) = AffinePermutation.pickAB(N, seed);
        randomnessRevealed = true;

        emit RandomnessRevealed(A, B, N);
    }

    /// @notice Function to claim new NFTs by user
    /// @dev Can use Multicall3 contracts to loop over this
    function claimNft(address user, uint256 userEntryIndex) external nonReentrant {
        // Verify randomness revealed
        if (!randomnessRevealed) revert RandomnessNotRevealed();

        // Cache user entries
        uint256[] memory userEntryArray = userEntries[user];

        // Verify there are entries to claim
        if (userEntryArray.length == 0) revert NoEntriesToClaim();

        // Verify that the userEntryIndex is within the userEntryArray
        if (userEntryIndex >= userEntryArray.length) revert InvalidUserEntryIndex();

        // Original entry index
        uint256 origEntryIndex = userEntryArray[userEntryIndex];

        // Calculate entry to claim, accounting for edge case if less than 2 entries
        uint256 calcEntryIndex = N > 1 ? AffinePermutation.permute(origEntryIndex, N, A, B) : 1;

        // Get new entry
        Entry memory calcEntry = entries[calcEntryIndex];

        // Verify entry not claimed
        if (calcEntry.claimed) revert EntryAlreadyClaimed();

        // Mark entry as claimed
        entries[calcEntryIndex].claimed = true;

        // Send NFT
        if (calcEntry.nftType == NftType.ERC721) {
            IERC721(calcEntry.nftAddress).safeTransferFrom(address(this), user, calcEntry.tokenId);
        } else {
            IERC1155(calcEntry.nftAddress).safeTransferFrom(address(this), user, calcEntry.tokenId, 1, "");
        }

        emit NftClaimed(user, calcEntry.nftAddress, calcEntry.tokenId);
    }

    /// @notice Function to cancel in case the randomness secret is lost or owner abandons the contract
    function cancel() external {
        // Verify randomness not revealed
        if (randomnessRevealed) revert RandomnessIsRevealed();

        // Verify enough time has passed
        if (block.timestamp <= deadline + CANCELATION_BUFFER) revert CannotCancel();

        // Cancel
        canceled = true;
        emit Canceled();
    }

    /// @notice Function to reclaim under a canceled condition
    /// @dev Can use Multicall3 contracts to loop over this
    function reclaimNft(address user, uint256 userEntryIndex) external nonReentrant {
        // Verify canceled
        if (!canceled) revert NotCanceled();

        // Cache user entries
        uint256[] memory userEntryArray = userEntries[user];

        // Verify there are entries to claim
        if (userEntryArray.length == 0) revert NoEntriesToClaim();

        // Verify that the userEntryIndex is within the userEntryArray
        if (userEntryIndex >= userEntryArray.length) revert InvalidUserEntryIndex();

        // Original entry index
        uint256 origEntryIndex = userEntryArray[userEntryIndex];

        // Get entry
        Entry memory entry = entries[origEntryIndex];

        // Verify entry not claimed
        if (entry.claimed) revert EntryAlreadyClaimed();

        // Mark entry as claimed
        entries[origEntryIndex].claimed = true;

        // Send NFT
        if (entry.nftType == NftType.ERC721) {
            IERC721(entry.nftAddress).safeTransferFrom(address(this), user, entry.tokenId);
        } else {
            IERC1155(entry.nftAddress).safeTransferFrom(address(this), user, entry.tokenId, 1, "");
        }

        emit NftClaimed(user, entry.nftAddress, entry.tokenId);
    }

    /////////////////////////////////////////////////////////////////////
    /// Admin Functions
    /////////////////////////////////////////////////////////////////////

    /// @notice Function to allow/disallow nft contracts from being submitted
    function allowNftContracts(address[] memory __allowedNftContracts, bool allowed) external onlyOwner {
        _allowNftContracts(__allowedNftContracts, allowed);
    }

    /// @notice Internal helper to allow/disallow nft contracts from being submitted
    function _allowNftContracts(address[] memory __allowedNftContracts, bool allowed) internal {
        for (uint256 i = 0; i < __allowedNftContracts.length; i++) {
            address nftContract = __allowedNftContracts[i];
            allowedNftContracts[nftContract] = allowed;
            emit NftContractAllowed(nftContract, allowed);
        }
    }

    /// @notice Function to withdraw currency from the contract in case it is sent
    /// @dev Requires owner to call the function
    function withdrawCurrency(address currencyAddress, address recipient, uint256 value)
        external
        virtual
        onlyOwner
        nonReentrant
    {
        _sendCurrency(currencyAddress, recipient, value);
    }

    /// @notice Internal helper function to send currency based on currency address and value
    function _sendCurrency(address currencyAddress, address recipient, uint256 value) internal {
        if (recipient == address(0)) revert CannotSendToZeroAddress();
        if (currencyAddress == address(0)) {
            // Using Address.sendValue is fine here against griefing as it can't be used to block anyone else's actions
            payable(recipient).sendValue(value);
        } else {
            IERC20(currencyAddress).safeTransfer(recipient, value);
        }
    }

    /// @notice Function to withdraw stuck ERC-721 tokens that were not sent with safeTransferFrom
    /// @dev Requires owner to call the function
    function withdrawERC721(address nftAddress, address recipient, uint256 tokenId)
        external
        virtual
        onlyOwner
        nonReentrant
    {
        if (erc721TokensEntered[nftAddress][tokenId]) revert ERC721TokenEntered();
        IERC721(nftAddress).safeTransferFrom(address(this), recipient, tokenId);
    }

    /////////////////////////////////////////////////////////////////////
    /// ERC-165 Function
    /////////////////////////////////////////////////////////////////////

    /// @inheritdoc IERC165
    function supportsInterface(bytes4 interfaceId) public view override(ERC165, IERC165) returns (bool) {
        return (
            ERC165.supportsInterface(interfaceId) || interfaceId == type(IERC1155Receiver).interfaceId
                || interfaceId == type(IERC721Receiver).interfaceId
        );
    }
}
