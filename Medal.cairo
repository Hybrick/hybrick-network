use starknet::ContractAddress;
use core::byte_array::ByteArray;
use core::traits::{Into, TryInto};
use core::option::OptionTrait;
use core::serde::Serde;

#[derive(Drop, starknet::Store, Copy, Serde)]
#[allow(starknet::store_no_default_variant)]
enum RentalType {
    Long,
    Short,
}

#[derive(Drop, starknet::Store, Copy, Serde)]
struct MedalMetadata {
    user_id: ContractAddress,
    rental_type: RentalType,
    rental_duration_in_days: u64,
    property_id: u64,
}

#[starknet::interface]
pub trait IMedal<T> {
    fn mint_medal(ref self: T, recipient: ContractAddress, metadata: MedalMetadata) -> u256;
    fn get_medal_metadata(self: @T, token_id: u256) -> MedalMetadata;
    fn add_admin(ref self: T, admin: ContractAddress);
    fn remove_admin(ref self: T, admin: ContractAddress);
    fn add_property_owner(ref self: T, property_id: u64, owner: ContractAddress);
    fn remove_property_owner(ref self: T, property_id: u64, owner: ContractAddress);
    fn is_admin(self: @T, address: ContractAddress) -> bool;
    fn is_property_owner(self: @T, property_id: u64, address: ContractAddress) -> bool;
    fn owner(self: @T) -> ContractAddress;
    fn transfer_ownership(ref self: T, new_owner: ContractAddress);
}

#[starknet::contract]
pub mod Medal {
    use super::{ContractAddress, IMedal, MedalMetadata, RentalType};
    use starknet::storage::{Map, StorageMapReadAccess, StorageMapWriteAccess};
    use starknet::get_caller_address;

    #[storage]
    struct Storage {
        // Basic ERC721 storage
        token_owner: Map<u256, ContractAddress>,
        token_approved: Map<u256, ContractAddress>,
        operator_approvals: Map<(ContractAddress, ContractAddress), bool>,
        balance: Map<ContractAddress, u256>,
        
        // Metadata storage
        token_metadata: Map<u256, MedalMetadata>,
        
        // Role management
        admins: Map<ContractAddress, bool>,
        property_owners: Map<(u64, ContractAddress), bool>,
        
        // Contract info
        owner: Map<(), ContractAddress>,
        token_counter: Map<(), u256>,
    }

    #[event]
    #[derive(Drop, starknet::Event)]
    enum Event {
        MedalMinted: MedalMinted,
        AdminAdded: AdminAdded,
        AdminRemoved: AdminRemoved,
        PropertyOwnerAdded: PropertyOwnerAdded,
        PropertyOwnerRemoved: PropertyOwnerRemoved,
        OwnershipTransferred: OwnershipTransferred,
    }

    #[derive(Drop, starknet::Event)]
    struct MedalMinted {
        #[key]
        recipient: ContractAddress,
        #[key]
        token_id: u256,
        #[key]
        property_id: u64,
        rental_type: RentalType,
        rental_duration_in_days: u64,
    }

    #[derive(Drop, starknet::Event)]
    struct AdminAdded {
        #[key]
        admin: ContractAddress,
    }

    #[derive(Drop, starknet::Event)]
    struct AdminRemoved {
        #[key]
        admin: ContractAddress,
    }

    #[derive(Drop, starknet::Event)]
    struct PropertyOwnerAdded {
        #[key]
        property_id: u64,
        #[key]
        owner: ContractAddress,
    }

    #[derive(Drop, starknet::Event)]
    struct PropertyOwnerRemoved {
        #[key]
        property_id: u64,
        #[key]
        owner: ContractAddress,
    }

    #[derive(Drop, starknet::Event)]
    struct OwnershipTransferred {
        #[key]
        previous_owner: ContractAddress,
        #[key]
        new_owner: ContractAddress,
    }

    #[constructor]
    fn constructor(ref self: ContractState, owner: ContractAddress) {
        self.owner.write((), owner);
        self.token_counter.write((), 0);
        
        // Add owner as initial admin
        self.admins.write(owner, true);
    }

    #[abi(embed_v0)]
    impl MedalImpl of IMedal<ContractState> {
        fn mint_medal(ref self: ContractState, recipient: ContractAddress, metadata: MedalMetadata) -> u256 {
            // Check if caller is admin or property owner
            let caller = get_caller_address();
            let is_admin = self.admins.read(caller);
            let is_property_owner = self.property_owners.read((metadata.property_id, caller));
            let contract_owner = self.owner.read(());
            
            assert(
                is_admin || is_property_owner || contract_owner == caller,
                'Not authorized'
            );
            
            // Validate metadata
            assert(metadata.user_id == recipient, 'Invalid user ID');
            assert(metadata.property_id > 0, 'Invalid property ID');
            assert(metadata.rental_duration_in_days > 0, 'Invalid duration');
            
            // Increment token counter
            let current_counter = self.token_counter.read(());
            let token_id = current_counter + 1;
            self.token_counter.write((), token_id);
            
            // Mint token
            self.token_owner.write(token_id, recipient);
            let current_balance = self.balance.read(recipient);
            self.balance.write(recipient, current_balance + 1);
            
            // Store metadata
            self.token_metadata.write(token_id, metadata);
            
            // Emit event
            self.emit(MedalMinted {
                recipient,
                token_id,
                property_id: metadata.property_id,
                rental_type: metadata.rental_type,
                rental_duration_in_days: metadata.rental_duration_in_days,
            });
            
            token_id
        }

        fn get_medal_metadata(self: @ContractState, token_id: u256) -> MedalMetadata {
            let token_owner = self.token_owner.read(token_id);
            assert(token_owner != 0.try_into().unwrap(), 'Token not found');
            self.token_metadata.read(token_id)
        }

        fn add_admin(ref self: ContractState, admin: ContractAddress) {
            assert(self.owner.read(()) == get_caller_address(), 'Not owner');
            self.admins.write(admin, true);
            self.emit(AdminAdded { admin });
        }

        fn remove_admin(ref self: ContractState, admin: ContractAddress) {
            assert(self.owner.read(()) == get_caller_address(), 'Not owner');
            assert(admin != self.owner.read(()), 'Cannot remove owner');
            self.admins.write(admin, false);
            self.emit(AdminRemoved { admin });
        }

        fn add_property_owner(ref self: ContractState, property_id: u64, owner: ContractAddress) {
            let caller = get_caller_address();
            let is_admin = self.admins.read(caller);
            assert(
                is_admin || self.owner.read(()) == caller,
                'Not authorized'
            );
            self.property_owners.write((property_id, owner), true);
            self.emit(PropertyOwnerAdded { property_id, owner });
        }

        fn remove_property_owner(ref self: ContractState, property_id: u64, owner: ContractAddress) {
            let caller = get_caller_address();
            let is_admin = self.admins.read(caller);
            assert(
                is_admin || self.owner.read(()) == caller,
                'Not authorized'
            );
            self.property_owners.write((property_id, owner), false);
            self.emit(PropertyOwnerRemoved { property_id, owner });
        }

        fn is_admin(self: @ContractState, address: ContractAddress) -> bool {
            self.admins.read(address)
        }

        fn is_property_owner(self: @ContractState, property_id: u64, address: ContractAddress) -> bool {
            self.property_owners.read((property_id, address))
        }

        fn owner(self: @ContractState) -> ContractAddress {
            self.owner.read(())
        }

        fn transfer_ownership(ref self: ContractState, new_owner: ContractAddress) {
            assert(self.owner.read(()) == get_caller_address(), 'Not owner');
            let previous_owner = self.owner.read(());
            self.owner.write((), new_owner);
            
            // Remove previous owner from admins and add new owner
            self.admins.write(previous_owner, false);
            self.admins.write(new_owner, true);
            
            self.emit(OwnershipTransferred { previous_owner, new_owner });
        }
    }
}
