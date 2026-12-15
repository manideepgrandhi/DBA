import json, os
D = os.path.join(os.path.dirname(__file__), "data")
H = "c7xyzdemo123"
profiles = {  # profile -> account
    "dev": "000123456789", "prod": "111111111111", "dr": "222222222222", "nonprod": "333333333333"}
aliases = {"000123456789": "", "111111111111": "prod-alias", "222222222222": "", "333333333333": "nonprod-alias"}
regions = ["ap-south-1", "eu-west-1", "us-east-1", "us-west-2"]

def arn(a, r, c): return f"arn:aws:rds:{r}:{a}:cluster:{c}"
def cluster(a, r, c, members, engine="aurora-postgresql", ver="16.6", status="available"):
    # members: list of (instance, is_writer)
    return {"DBClusterIdentifier": c, "DBClusterArn": arn(a, r, c), "Engine": engine, "EngineVersion": ver,
            "Status": status,
            "Endpoint": f"{c}.cluster-{H}.{r}.rds.amazonaws.com",
            "ReaderEndpoint": f"{c}.cluster-ro-{H}.{r}.rds.amazonaws.com",
            "DBClusterMembers": [{"DBInstanceIdentifier": i, "IsClusterWriter": w} for i, w in members]}

C = {  # (account, region) -> clusters
 ("000123456789", "ap-south-1"): [cluster("000123456789", "ap-south-1", "dev-app-cluster", [("dev-app-1", True), ("dev-app-2", False)])],
 ("000123456789", "eu-west-1"): [cluster("000123456789", "eu-west-1", "prod-crm-euw1", [("prod-crm-euw1-1", False)])],
 ("111111111111", "us-east-1"): [
     cluster("111111111111", "us-east-1", "prod-pay-use1", [("pay-1", True), ("pay-2", False), ("pay-3", False)], ver="16.4"),
     cluster("111111111111", "us-east-1", "prod-crm-use1", [("crm-1", True), ("crm-2", False)]),
     cluster("111111111111", "us-east-1", "prod-mysql-use1", [("my-1", True)], engine="aurora-mysql"),
     cluster("111111111111", "us-east-1", "legacy-pg-use1", [("lg-1", True)], engine="postgres")],
 ("111111111111", "ap-south-1"): [cluster("111111111111", "ap-south-1", "prod-orders-aps1",
     [("ord-1", True), ("ord-2", False), ("ord-3", False), ("ord-4", False)], ver="15.10")],
 ("222222222222", "us-west-2"): [
     cluster("222222222222", "us-west-2", "prod-pay-usw2", [("pay-usw2-1", False), ("pay-usw2-2", False)], ver="16.4"),
     cluster("222222222222", "us-west-2", "prod-crm-usw2", [("crm-usw2-1", False)])],
 ("333333333333", "us-east-1"): [
     cluster("333333333333", "us-east-1", "qa-single-node", [("qa-1", True)]),
     cluster("333333333333", "us-east-1", "qa-billing-use1", [("qb-1", False), ("qb-2", False)])],
}
G = {  # account -> global clusters it can see
 "000123456789": [("prod-crm-global", [(arn("111111111111", "us-east-1", "prod-crm-use1"), True),
     (arn("000123456789", "eu-west-1", "prod-crm-euw1"), False), (arn("222222222222", "us-west-2", "prod-crm-usw2"), False)])],
 "111111111111": [
     ("prod-pay-global", [(arn("111111111111", "us-east-1", "prod-pay-use1"), True), (arn("222222222222", "us-west-2", "prod-pay-usw2"), False)]),
     ("prod-crm-global", [(arn("111111111111", "us-east-1", "prod-crm-use1"), True),
     (arn("000123456789", "eu-west-1", "prod-crm-euw1"), False), (arn("222222222222", "us-west-2", "prod-crm-usw2"), False)])],
 "222222222222": [
     ("prod-pay-global", [(arn("111111111111", "us-east-1", "prod-pay-use1"), True), (arn("222222222222", "us-west-2", "prod-pay-usw2"), False)]),
     ("prod-crm-global", [(arn("111111111111", "us-east-1", "prod-crm-use1"), True),
     (arn("000123456789", "eu-west-1", "prod-crm-euw1"), False), (arn("222222222222", "us-west-2", "prod-crm-usw2"), False)])],
 # remote primary lives in 444444444444, which has no profile
 "333333333333": [("qa-billing-global", [(arn("444444444444", "eu-central-1", "bill-euc1"), True),
     (arn("333333333333", "us-east-1", "qa-billing-use1"), False)])],
}
os.makedirs(D, exist_ok=True)
json.dump({"profiles": profiles, "aliases": aliases, "regions": regions}, open(f"{D}/meta.json", "w"), indent=1)
for (a, r), cl in C.items():
    json.dump({"DBClusters": cl}, open(f"{D}/clusters_{a}_{r}.json", "w"), indent=1)
for a, gs in G.items():
    json.dump({"GlobalClusters": [{"GlobalClusterIdentifier": g, "Engine": "aurora-postgresql",
        "GlobalClusterMembers": [{"DBClusterArn": x, "IsWriter": w, "Readers": []} for x, w in m]} for g, m in gs]},
        open(f"{D}/globals_{a}.json", "w"), indent=1)
print("fixtures written")
