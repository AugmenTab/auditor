CREATE TABLE sources (id TEXT NOT NULL PRIMARY KEY, status TEXT);
CREATE TABLE commits (source TEXT NOT NULL REFERENCES sources(id), token TEXT NOT NULL, day TEXT NOT NULL, PRIMARY KEY(source,token));
CREATE TABLE language_counts (source TEXT NOT NULL, token TEXT NOT NULL, language TEXT NOT NULL, additions INTEGER NOT NULL CHECK(additions >= 0), deletions INTEGER NOT NULL CHECK(deletions >= 0), PRIMARY KEY(source,token,language), FOREIGN KEY(source,token) REFERENCES commits(source,token));
CREATE TABLE technology_evidence (source TEXT NOT NULL, token TEXT NOT NULL, technology TEXT NOT NULL, kind TEXT NOT NULL CHECK(kind IN ('direct','file','project')), PRIMARY KEY(source,token,technology,kind), FOREIGN KEY(source,token) REFERENCES commits(source,token));
CREATE TABLE declarations (source TEXT NOT NULL, token TEXT NOT NULL, mode TEXT NOT NULL, PRIMARY KEY(source,token), FOREIGN KEY(source,token) REFERENCES commits(source,token));
PRAGMA user_version = 1;
