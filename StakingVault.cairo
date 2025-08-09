use starknet::{ContractAddress};

#[starknet::interface]
trait IERC20<TContractState> {
    fn transfer_from(
        ref self: TContractState, sender: ContractAddress, recipient: ContractAddress, amount: u256,
    ) -> bool;
    fn transfer(ref self: TContractState, recipient: ContractAddress, amount: u256) -> bool;
    fn approve(ref self: TContractState, spender: ContractAddress, amount: u256) -> bool;
}

#[starknet::interface]
trait IVesu<TContractState> {
    fn deposit(ref self: TContractState, assets: u256, receiver: ContractAddress) -> u256;
    fn withdraw(ref self: TContractState, shares: u256, receiver: ContractAddress) -> u256;
}

#[starknet::interface]
pub trait IStakingVault<T> {
    // Deposit function
    fn deposit(ref self: T, amount: u256);

    // Withdraw function
    fn withdraw(ref self: T, amount: u256);

    // Getter functions
    fn get_total_deposits(self: @T) -> u256;
    fn get_total_withdrawals(self: @T) -> u256;
    fn get_staking_token_address(self: @T) -> ContractAddress;
    fn get_vesu_address(self: @T) -> ContractAddress;
    
}

#[starknet::contract]
mod StakingVault {
    use starknet::contract_address::ContractAddress;
    use starknet::storage::{
        Map, StorageMapReadAccess, StorageMapWriteAccess, StoragePointerReadAccess,
        StoragePointerWriteAccess,
    };
    use starknet::{get_caller_address, get_contract_address};
    use super::{
        IStakingVault, IERC20, IVesu, IERC20Dispatcher, IVesuDispatcher
    };

    #[event]
    #[derive(Drop, starknet::Event)]
    enum Event {
        Deposit: Deposit,
        Withdraw: Withdraw,
    }

    #[derive(Drop, starknet::Event)]
    struct Deposit {
        user: ContractAddress,
        amount: u256,
        shares: u256,
    }

    #[derive(Drop, starknet::Event)]
    struct Withdraw {
        user: ContractAddress,
        amount: u256,
        shares: u256,
    }

    #[storage]
    struct Storage {
        owner: ContractAddress,
        total_deposits: u256,
        total_withdrawals: u256,
        staking_token_address: ContractAddress,
        vesu_address: ContractAddress,
        user_deposits: Map<ContractAddress, u256>,
        user_shares: Map<ContractAddress, u256>,
        paused: bool, // Emergency pause flag
    }

    // Admin: Pause contract
    fn pause(ref self: ContractState) {
        self.assert_owner();
        self.paused.write(true);
    }

    // Admin: Unpause contract
    fn unpause(ref self: ContractState) {
        self.assert_owner();
        self.paused.write(false);
    }

    // Admin: Update VESU address
    fn set_vesu_address(ref self: ContractState, new_vesu: ContractAddress) {
        self.assert_owner();
        self.vesu_address.write(new_vesu);
    }

    // Admin: Update staking token address
    fn set_staking_token_address(ref self: ContractState, new_token: ContractAddress) {
        self.assert_owner();
        self.staking_token_address.write(new_token);
    }

    fn assert_not_paused(self: @ContractState) {
        assert(!self.paused.read(), 'Contract is paused');
    }

    fn assert_owner(self: @ContractState) {
        let caller = get_caller_address();
        assert(caller == self.owner.read(), 'Only owner');
    }

    #[constructor]
    fn constructor(
        ref self: ContractState,
        owner: ContractAddress,
        staking_token_address: ContractAddress,
        vesu_address: ContractAddress,
    ) {
        self.owner.write(owner);
        self.staking_token_address.write(staking_token_address);
        self.vesu_address.write(vesu_address);
    }

    #[abi(embed_v0)]
    impl StakingVaultImpl of IStakingVault<ContractState> {
        fn get_vesu_address(self: @ContractState) -> ContractAddress {
            self.vesu_address.read()
        }

        fn get_staking_token_address(self: @ContractState) -> ContractAddress {
            self.staking_token_address.read()
        }

        fn deposit(ref self: ContractState, amount: u256) {
            self.assert_not_paused();
            assert(amount > 0, 'Amount must be greater than 0');

            let caller = get_caller_address();
            let staking_token_address = self.get_staking_token_address();
            let vesu_address = self.get_vesu_address();

            // Transfer tokens from user
            let staking_token_contract = IERC20Dispatcher { contract_address: staking_token_address };
            assert(
                staking_token_contract.transfer_from(caller, get_contract_address(), amount),
                'Transfer failed',
            );

            // Approve VESU contract to spend tokens
            assert(staking_token_contract.approve(vesu_address, amount), 'Approval failed');

            // Deposit assets into VESU protocol
            let vesu_contract = IVesuDispatcher { contract_address: vesu_address };
            let shares = vesu_contract.deposit(amount, get_contract_address());

            // Update state
            self.total_deposits.write(self.total_deposits.read() + amount);
            self.user_deposits.write(caller, self.user_deposits.read(caller) + amount);
            self.user_shares.write(caller, self.user_shares.read(caller) + shares);

            // Emit events
            self.emit(Deposit { user: caller, amount: amount, shares: shares });
        }

        /// Withdraw a proportional amount of shares and tokens
        /// @param amount The amount of tokens to withdraw (proportional to user's deposit)
        fn withdraw(ref self: ContractState, amount: u256) {
            self.assert_not_paused();
            assert(amount > 0, 'Amount must be greater than 0');
            let caller = get_caller_address();
            let user_deposit = self.user_deposits.read(caller);
            let user_shares = self.user_shares.read(caller);
            assert(user_deposit >= amount, 'Insufficient balance');
            assert(user_shares > 0, 'No shares to withdraw');

            // Calculate proportional shares to withdraw
            // shares_to_withdraw = user_shares * amount / user_deposit
            let shares_to_withdraw = user_shares * amount / user_deposit;
            assert(shares_to_withdraw > 0, 'Withdraw amount too small');

            let vesu_address = self.get_vesu_address();
            let vesu_contract = IVesuDispatcher { contract_address: vesu_address };
            let withdrawn_amount = vesu_contract.withdraw(shares_to_withdraw, caller);

            // Update state
            self.total_withdrawals.write(self.total_withdrawals.read() + withdrawn_amount);
            self.user_deposits.write(caller, user_deposit - amount);
            self.user_shares.write(caller, user_shares - shares_to_withdraw);

            // Emit event
            self.emit(Withdraw { user: caller, amount: withdrawn_amount, shares: shares_to_withdraw });
        }

        fn get_total_deposits(self: @ContractState) -> u256 {
            self.total_deposits.read()
        }

        fn get_total_withdrawals(self: @ContractState) -> u256 {
            self.total_withdrawals.read()
        }
    }
}