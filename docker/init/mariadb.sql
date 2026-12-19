SET NAMES utf8mb4;
SET SESSION max_recursive_iterations = 1000000;
CREATE TABLE users (id INT PRIMARY KEY AUTO_INCREMENT, name VARCHAR(100), email VARCHAR(200) UNIQUE NOT NULL, created_at DATETIME, balance DECIMAL(12,4));
CREATE TABLE orders (id INT PRIMARY KEY AUTO_INCREMENT, user_id INT, total DECIMAL(10,2), FOREIGN KEY (user_id) REFERENCES users(id));
CREATE TABLE `order items` (id INT PRIMARY KEY AUTO_INCREMENT, `my col` TEXT, `we``ird` INT);
CREATE TABLE nokey (a INT, b TEXT);
CREATE TABLE blobs (id INT PRIMARY KEY AUTO_INCREMENT, data BLOB);
CREATE TABLE big (id INT PRIMARY KEY, v VARCHAR(20));
INSERT INTO users (name, email, created_at, balance) VALUES
 ('Alice', 'alice@example.com', '2024-01-01 10:00:00', 10.5000),
 ('Bob', 'bob@example.com', '2024-02-01 11:30:00', 0),
 ('Zoë 🙂', 'zoe@example.com', '2024-03-01 12:45:00', 99.9900);
INSERT INTO orders (user_id, total) VALUES (1, 19.99), (1, 5.00), (2, 42.50);
INSERT INTO `order items` (`my col`, `we``ird`) VALUES ('a', 1), ('b', 2);
INSERT INTO nokey VALUES (1, 'x'), (2, 'y');
INSERT INTO blobs (data) VALUES (X'DEADBEEF');
DELIMITER //
CREATE PROCEDURE two_results() BEGIN SELECT 1; SELECT 2; END//
DELIMITER ;
INSERT INTO big WITH RECURSIVE s(n) AS (SELECT 1 UNION ALL SELECT n+1 FROM s WHERE n < 200000) SELECT n, CONCAT('v', n) FROM s;
INSTALL SONAME 'auth_ed25519';
CREATE USER 'ed'@'%' IDENTIFIED VIA ed25519 USING PASSWORD('edpass');
GRANT ALL ON shop.* TO 'ed'@'%';
