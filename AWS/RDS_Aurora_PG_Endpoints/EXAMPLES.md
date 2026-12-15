# aurora_pg_endpoints_report.sh: examples

All output below comes from the mock AWS fleet in `tests/mock/` (fake accounts and cluster names).
To try the examples with the mock: `PATH="$PWD/tests/mock:$PATH" ./aurora_pg_endpoints_report.sh -o ''`.
With `-o ''` the CSV is printed on the screen; progress lines go to the error output and are left out here.

## 1. All accounts and regions from the conf file

The conf lists `profile=dev,prod,dr,nonprod` and `all-regions=yes`. Clusters of the same global database
are listed together (primary first, then secondaries by region); standalone clusters come after.

```
$ ./aurora_pg_endpoints_report.sh -o ''
"account_id","account_name","region","cluster_id","engine_version","status","writer_endpoint","reader_endpoint","writer_count","reader_count","total_instances","global_cluster_id","global_role","endpoint_writable","remote_count","remote_account_id","remote_account_name","remote_region","remote_cluster_id","remote_global_role","remote_writer_endpoint","remote_reader_endpoint","remote_writer_count","remote_reader_count","remote_endpoint_writable","notes"
"111111111111","prod-payments","us-east-1","prod-crm-use1","16.6","available","prod-crm-use1.cluster-c7xyzdemo123.us-east-1.rds.amazonaws.com","prod-crm-use1.cluster-ro-c7xyzdemo123.us-east-1.rds.amazonaws.com","1","1","2","prod-crm-global","primary","yes","2","000123456789; 222222222222","dev-sandbox; dr-payments","eu-west-1; us-west-2","prod-crm-euw1; prod-crm-usw2","secondary; secondary","prod-crm-euw1.cluster-c7xyzdemo123.eu-west-1.rds.amazonaws.com; prod-crm-usw2.cluster-c7xyzdemo123.us-west-2.rds.amazonaws.com","prod-crm-euw1.cluster-ro-c7xyzdemo123.eu-west-1.rds.amazonaws.com; prod-crm-usw2.cluster-ro-c7xyzdemo123.us-west-2.rds.amazonaws.com","0; 0","1; 1","no; no",""
"=""000123456789""","dev-sandbox","eu-west-1","prod-crm-euw1","16.6","available","prod-crm-euw1.cluster-c7xyzdemo123.eu-west-1.rds.amazonaws.com","prod-crm-euw1.cluster-ro-c7xyzdemo123.eu-west-1.rds.amazonaws.com","0","1","1","prod-crm-global","secondary","no","2","111111111111; 222222222222","prod-payments; dr-payments","us-east-1; us-west-2","prod-crm-use1; prod-crm-usw2","primary; secondary","prod-crm-use1.cluster-c7xyzdemo123.us-east-1.rds.amazonaws.com; prod-crm-usw2.cluster-c7xyzdemo123.us-west-2.rds.amazonaws.com","prod-crm-use1.cluster-ro-c7xyzdemo123.us-east-1.rds.amazonaws.com; prod-crm-usw2.cluster-ro-c7xyzdemo123.us-west-2.rds.amazonaws.com","1; 0","1; 1","yes; no","Secondary cluster: writer endpoint is read-only unless promoted"
"222222222222","dr-payments","us-west-2","prod-crm-usw2","16.6","available","prod-crm-usw2.cluster-c7xyzdemo123.us-west-2.rds.amazonaws.com","prod-crm-usw2.cluster-ro-c7xyzdemo123.us-west-2.rds.amazonaws.com","0","1","1","prod-crm-global","secondary","no","2","000123456789; 111111111111","dev-sandbox; prod-payments","eu-west-1; us-east-1","prod-crm-euw1; prod-crm-use1","secondary; primary","prod-crm-euw1.cluster-c7xyzdemo123.eu-west-1.rds.amazonaws.com; prod-crm-use1.cluster-c7xyzdemo123.us-east-1.rds.amazonaws.com","prod-crm-euw1.cluster-ro-c7xyzdemo123.eu-west-1.rds.amazonaws.com; prod-crm-use1.cluster-ro-c7xyzdemo123.us-east-1.rds.amazonaws.com","0; 1","1; 1","no; yes","Secondary cluster: writer endpoint is read-only unless promoted"
"111111111111","prod-payments","us-east-1","prod-pay-use1","16.4","available","prod-pay-use1.cluster-c7xyzdemo123.us-east-1.rds.amazonaws.com","prod-pay-use1.cluster-ro-c7xyzdemo123.us-east-1.rds.amazonaws.com","1","2","3","prod-pay-global","primary","yes","1","222222222222","dr-payments","us-west-2","prod-pay-usw2","secondary","prod-pay-usw2.cluster-c7xyzdemo123.us-west-2.rds.amazonaws.com","prod-pay-usw2.cluster-ro-c7xyzdemo123.us-west-2.rds.amazonaws.com","0","2","no",""
"222222222222","dr-payments","us-west-2","prod-pay-usw2","16.4","available","prod-pay-usw2.cluster-c7xyzdemo123.us-west-2.rds.amazonaws.com","prod-pay-usw2.cluster-ro-c7xyzdemo123.us-west-2.rds.amazonaws.com","0","2","2","prod-pay-global","secondary","no","1","111111111111","prod-payments","us-east-1","prod-pay-use1","primary","prod-pay-use1.cluster-c7xyzdemo123.us-east-1.rds.amazonaws.com","prod-pay-use1.cluster-ro-c7xyzdemo123.us-east-1.rds.amazonaws.com","1","2","yes","Secondary cluster: writer endpoint is read-only unless promoted"
"333333333333","nonprod-shared","us-east-1","qa-billing-use1","16.6","available","qa-billing-use1.cluster-c7xyzdemo123.us-east-1.rds.amazonaws.com","qa-billing-use1.cluster-ro-c7xyzdemo123.us-east-1.rds.amazonaws.com","0","2","2","qa-billing-global","secondary","no","1","444444444444","","eu-central-1","bill-euc1","primary","","","","","yes","Remote cluster bill-euc1 in account 444444444444 (eu-central-1): no AWS profile for that account; only global cluster details shown; Secondary cluster: writer endpoint is read-only unless promoted"
"=""000123456789""","dev-sandbox","ap-south-1","dev-app-cluster","16.6","available","dev-app-cluster.cluster-c7xyzdemo123.ap-south-1.rds.amazonaws.com","dev-app-cluster.cluster-ro-c7xyzdemo123.ap-south-1.rds.amazonaws.com","1","1","2","","standalone","yes","0","","","","","","","","","","",""
"111111111111","prod-payments","ap-south-1","prod-orders-aps1","15.10","available","prod-orders-aps1.cluster-c7xyzdemo123.ap-south-1.rds.amazonaws.com","prod-orders-aps1.cluster-ro-c7xyzdemo123.ap-south-1.rds.amazonaws.com","1","3","4","","standalone","yes","0","","","","","","","","","","",""
"333333333333","nonprod-shared","us-east-1","qa-single-node","16.6","available","qa-single-node.cluster-c7xyzdemo123.us-east-1.rds.amazonaws.com","qa-single-node.cluster-ro-c7xyzdemo123.us-east-1.rds.amazonaws.com","1","0","1","","standalone","yes","0","","","","","","","","","","",""
```

The full file is also in [samples/aurora_pg_endpoints_sample.csv](samples/aurora_pg_endpoints_sample.csv).

## 2. One account, one region

The remote secondary in us-west-2 is still described, because the `dr` profile can read that account.

```
$ ./aurora_pg_endpoints_report.sh -P prod -r us-east-1 -o ''
$ ./aurora_pg_endpoints_report.sh -P prod -r us-east-1
"account_id","account_name","region","cluster_id","engine_version","status","writer_endpoint","reader_endpoint","writer_count","reader_count","total_instances","global_cluster_id","global_role","endpoint_writable","remote_count","remote_account_id","remote_account_name","remote_region","remote_cluster_id","remote_global_role","remote_writer_endpoint","remote_reader_endpoint","remote_writer_count","remote_reader_count","remote_endpoint_writable","notes"
"111111111111","prod-payments","us-east-1","prod-crm-use1","16.6","available","prod-crm-use1.cluster-c7xyzdemo123.us-east-1.rds.amazonaws.com","prod-crm-use1.cluster-ro-c7xyzdemo123.us-east-1.rds.amazonaws.com","1","1","2","prod-crm-global","primary","yes","2","000123456789; 222222222222","dev-sandbox; dr-payments","eu-west-1; us-west-2","prod-crm-euw1; prod-crm-usw2","secondary; secondary","; ","; ","; ","; ","no; no","Remote cluster prod-crm-euw1 in account 000123456789 (eu-west-1): no AWS profile for that account; only global cluster details shown; Remote cluster prod-crm-usw2 in account 222222222222 (us-west-2): no AWS profile for that account; only global cluster details shown"
"111111111111","prod-payments","us-east-1","prod-pay-use1","16.4","available","prod-pay-use1.cluster-c7xyzdemo123.us-east-1.rds.amazonaws.com","prod-pay-use1.cluster-ro-c7xyzdemo123.us-east-1.rds.amazonaws.com","1","2","3","prod-pay-global","primary","yes","1","222222222222","dr-payments","us-west-2","prod-pay-usw2","secondary","","","","","no","Remote cluster prod-pay-usw2 in account 222222222222 (us-west-2): no AWS profile for that account; only global cluster details shown"
```

## 3. Filter by cluster name

```
$ ./aurora_pg_endpoints_report.sh -i 'prod-crm-*' -o ''
$ ./aurora_pg_endpoints_report.sh -i prod-crm-*
"account_id","account_name","region","cluster_id","engine_version","status","writer_endpoint","reader_endpoint","writer_count","reader_count","total_instances","global_cluster_id","global_role","endpoint_writable","remote_count","remote_account_id","remote_account_name","remote_region","remote_cluster_id","remote_global_role","remote_writer_endpoint","remote_reader_endpoint","remote_writer_count","remote_reader_count","remote_endpoint_writable","notes"
"111111111111","prod-payments","us-east-1","prod-crm-use1","16.6","available","prod-crm-use1.cluster-c7xyzdemo123.us-east-1.rds.amazonaws.com","prod-crm-use1.cluster-ro-c7xyzdemo123.us-east-1.rds.amazonaws.com","1","1","2","prod-crm-global","primary","yes","2","000123456789; 222222222222","dev-sandbox; dr-payments","eu-west-1; us-west-2","prod-crm-euw1; prod-crm-usw2","secondary; secondary","prod-crm-euw1.cluster-c7xyzdemo123.eu-west-1.rds.amazonaws.com; prod-crm-usw2.cluster-c7xyzdemo123.us-west-2.rds.amazonaws.com","prod-crm-euw1.cluster-ro-c7xyzdemo123.eu-west-1.rds.amazonaws.com; prod-crm-usw2.cluster-ro-c7xyzdemo123.us-west-2.rds.amazonaws.com","0; 0","1; 1","no; no",""
"=""000123456789""","dev-sandbox","eu-west-1","prod-crm-euw1","16.6","available","prod-crm-euw1.cluster-c7xyzdemo123.eu-west-1.rds.amazonaws.com","prod-crm-euw1.cluster-ro-c7xyzdemo123.eu-west-1.rds.amazonaws.com","0","1","1","prod-crm-global","secondary","no","2","111111111111; 222222222222","prod-payments; dr-payments","us-east-1; us-west-2","prod-crm-use1; prod-crm-usw2","primary; secondary","prod-crm-use1.cluster-c7xyzdemo123.us-east-1.rds.amazonaws.com; prod-crm-usw2.cluster-c7xyzdemo123.us-west-2.rds.amazonaws.com","prod-crm-use1.cluster-ro-c7xyzdemo123.us-east-1.rds.amazonaws.com; prod-crm-usw2.cluster-ro-c7xyzdemo123.us-west-2.rds.amazonaws.com","1; 0","1; 1","yes; no","Secondary cluster: writer endpoint is read-only unless promoted"
"222222222222","dr-payments","us-west-2","prod-crm-usw2","16.6","available","prod-crm-usw2.cluster-c7xyzdemo123.us-west-2.rds.amazonaws.com","prod-crm-usw2.cluster-ro-c7xyzdemo123.us-west-2.rds.amazonaws.com","0","1","1","prod-crm-global","secondary","no","2","000123456789; 111111111111","dev-sandbox; prod-payments","eu-west-1; us-east-1","prod-crm-euw1; prod-crm-use1","secondary; primary","prod-crm-euw1.cluster-c7xyzdemo123.eu-west-1.rds.amazonaws.com; prod-crm-use1.cluster-c7xyzdemo123.us-east-1.rds.amazonaws.com","prod-crm-euw1.cluster-ro-c7xyzdemo123.eu-west-1.rds.amazonaws.com; prod-crm-use1.cluster-ro-c7xyzdemo123.us-east-1.rds.amazonaws.com","0; 1","1; 1","no; yes","Secondary cluster: writer endpoint is read-only unless promoted"
```

## 4. Remote cluster in an account with no profile

`qa-billing-use1` is a secondary of a global database whose primary `bill-euc1` is in account 444444444444.
No profile logs in to that account, so the remote account, region, cluster and role come from the global
database listing, the endpoints and counts stay blank, and `notes` says why.

```
$ ./aurora_pg_endpoints_report.sh -P nonprod -o ''
$ ./aurora_pg_endpoints_report.sh -P nonprod
"account_id","account_name","region","cluster_id","engine_version","status","writer_endpoint","reader_endpoint","writer_count","reader_count","total_instances","global_cluster_id","global_role","endpoint_writable","remote_count","remote_account_id","remote_account_name","remote_region","remote_cluster_id","remote_global_role","remote_writer_endpoint","remote_reader_endpoint","remote_writer_count","remote_reader_count","remote_endpoint_writable","notes"
"333333333333","nonprod-shared","us-east-1","qa-billing-use1","16.6","available","qa-billing-use1.cluster-c7xyzdemo123.us-east-1.rds.amazonaws.com","qa-billing-use1.cluster-ro-c7xyzdemo123.us-east-1.rds.amazonaws.com","0","2","2","qa-billing-global","secondary","no","1","444444444444","","eu-central-1","bill-euc1","primary","","","","","yes","Remote cluster bill-euc1 in account 444444444444 (eu-central-1): no AWS profile for that account; only global cluster details shown; Secondary cluster: writer endpoint is read-only unless promoted"
"333333333333","nonprod-shared","us-east-1","qa-single-node","16.6","available","qa-single-node.cluster-c7xyzdemo123.us-east-1.rds.amazonaws.com","qa-single-node.cluster-ro-c7xyzdemo123.us-east-1.rds.amazonaws.com","1","0","1","","standalone","yes","0","","","","","","","","","","",""
```

## 5. Write the CSV to a folder

```
$ ./aurora_pg_endpoints_report.sh
2026-12-15 10:56:56 [INFO] profile dev: account 000123456789
...
2026-12-15 10:56:56 [INFO] 9 Aurora PostgreSQL cluster(s) reported
CSV report: /home/user/DBA/AWS/RDS_Aurora_PG_Endpoints/reports/aurora_pg_endpoints_merged_4_accounts_20261215_105656.csv
```

## 6. Check the settings without calling AWS

```
$ ./aurora_pg_endpoints_report.sh --check-config
Settings file: /workspace/aurora-pg-endpoints/build/DBA/AWS/RDS_Aurora_PG_Endpoints/aurora_pg_endpoints_report.conf
  profile      = dev,prod,dr,nonprod
  all-regions  = yes
  region       = 
  identifier   = 
  output-dir   = ./reports
  prefix       = aurora_pg_endpoints
  log-file     = 
  parallel     = 4
  aws-timeout  = 30
  max-attempts = 5
  profiles in use : dev prod dr nonprod 
  all-regions     : yes
  regions in use  : (profile default)
  identifiers     : (all)
  account names   : 4
Settings OK
```
