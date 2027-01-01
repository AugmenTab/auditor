CREATE TABLE co_author_checks (source TEXT NOT NULL, token TEXT NOT NULL, matched INTEGER NOT NULL CHECK(matched IN (0,1)), PRIMARY KEY(source,token), FOREIGN KEY(source,token) REFERENCES commits(source,token)) WITHOUT ROWID;
PRAGMA user_version = 3;
