#@ client Operator machines that use the cluster through this primary without being part of it
.PHONY: client-add client-check client-init client-leave client-list client-remove

client-add: ## On the primary: let an operator machine use the cluster: NAME=<client> CLIENT_KEY='<its public key>'
	@scripts/client.sh add

client-check: ## On the operator machine: does the primary answer this client
	@scripts/client.sh check

client-init: ## On the operator machine: become a client of a primary elsewhere: PRIMARY=<user>@<address> [NAME=… PORT=…]
	@scripts/client.sh init

client-leave: ## On the operator machine: stop being a client; removes its key and settings
	@scripts/client.sh leave

client-list: ## On the primary: the clients, and the projects each has sent a commit of
	@scripts/client.sh list

client-remove: ## On the primary: take away a client's access: NAME=<client>
	@scripts/client.sh remove
