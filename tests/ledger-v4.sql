CREATE TABLE service_credits (source TEXT NOT NULL, token TEXT NOT NULL, service TEXT NOT NULL CHECK(service<>''), model TEXT NOT NULL, version TEXT NOT NULL, CHECK(version='' OR model<>''), PRIMARY KEY(source,token,service,model,version), FOREIGN KEY(source,token) REFERENCES co_author_checks(source,token)) WITHOUT ROWID;
PRAGMA user_version = 4;
