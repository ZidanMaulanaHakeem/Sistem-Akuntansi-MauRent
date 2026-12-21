# MauRent

### Smart Rental Management & Accounting System

**MauRent** is a web-based rental management and accounting platform designed to streamline rental business operations through integrated inventory management, rental transactions, equipment maintenance, revenue tracking, and financial reporting.

Developed by **Zidan Maulana Hakeem**.

\<p align="center">
&#x20; \<strong>Smart Operations. Integrated Accounting. Better Business Decisions.\</strong>
\</p>

---

## Live Application

**Live Demo:**
[https://zidanmaulanahakeem.github.io/Sistem-Akuntansi-MauRent/](https://zidanmaulanahakeem.github.io/Sistem-Akuntansi-MauRent/)

**Developer:** Zidan Maulana Hakeem
**Project:** MauRent
**Category:** Business Management & Accounting Information System

---

## Overview

MauRent is designed to help rental businesses manage their operational and financial activities within a centralized digital platform.

The system integrates rental operations with accounting processes, allowing business owners to monitor equipment availability, manage rental orders, track revenue, record maintenance expenses, and generate financial reports.

Unlike conventional rental management applications, MauRent incorporates accounting principles to connect operational transactions with financial records.

## Key Features

### 1. Business Dashboard

- Real-time inventory monitoring.
- Rental activity overview.
- Equipment utilization monitoring.
- Revenue and cash receipt analytics.
- Accounts receivable monitoring.
- Maintenance expense tracking.
- Monthly business performance charts.

### 2. Inventory Management

- Equipment registration and categorization.
- Stock availability monitoring.
- Rental and maintenance stock tracking.
- Equipment rental rate management.
- Inventory status monitoring.

### 3. Rental Order Management

- Customer and event information.
- Rental scheduling and duration management.
- Equipment selection and quantity management.
- Automatic rental price calculation.
- Down payment recording.
- Payment status monitoring.
- Equipment check-out and check-in.

### 4. Maintenance Management

- Equipment maintenance scheduling.
- Maintenance activity tracking.
- Damage and repair documentation.
- Technician assignment.
- Maintenance expense recording.
- Maintenance status monitoring.

### 5. Revenue Management

- Unearned revenue tracking.
- Earned revenue recognition.
- Rental payment monitoring.
- Partial payment and settlement recording.
- Overdue penalty tracking.
- Integration with accounting journals.

### 6. Financial Reporting

- General Journal.
- Trial Balance.
- Income Statement.
- Balance Sheet.
- Cash and Bank Balance Report.
- Accounts Receivable Monitoring.

Financial reports are generated from posted accounting journal entries.

### 7. User Authentication & Role Management

MauRent implements role-based access control through Supabase Authentication and database-level authorization.

| Role            | Access                                                    |
| --------------- | --------------------------------------------------------- |
| Admin           | Full system administration                                |
| Finance         | Financial and rental transaction management               |
| Crew Technician | Operational inventory, rental, and maintenance activities |

---

## Technology Stack

| Technology        | Purpose                |
| ----------------- | ---------------------- |
| HTML5             | Application structure  |
| CSS3              | User interface styling |
| JavaScript (ES6+) | Application logic      |
| Tailwind CSS      | UI utility framework   |
| Supabase          | Backend infrastructure |
| PostgreSQL        | Relational database    |
| Supabase Auth     | User authentication    |
| Chart.js          | Data visualization     |
| Font Awesome      | Icon library           |

---

## System Architecture

MauRent uses a lightweight web architecture with a JavaScript frontend connected directly to Supabase services.

**Frontend**

- HTML5
- CSS3
- Vanilla JavaScript
- Tailwind CSS

**Backend**

- Supabase Authentication
- Supabase PostgreSQL
- Database Functions (RPC)
- Row Level Security (RLS)

**Database Integration**

Operational transactions are connected to accounting records through database functions and journal posting mechanisms.

This architecture helps maintain transaction consistency and enforce role-based access at the database level.

---

## Accounting Integration

One of MauRent's core features is its integration between operational activities and accounting records.

The system applies accounting principles to several business processes:

| Business Activity      | Accounting Treatment                      |
| ---------------------- | ----------------------------------------- |
| Down Payment           | Cash/Bank & Unearned Revenue              |
| Rental Completion      | Revenue Recognition                       |
| Rental Settlement      | Cash/Bank & Accounts Receivable           |
| Maintenance Completion | Maintenance Expense & Maintenance Payable |
| Late Return Penalty    | Accounts Receivable & Penalty Revenue     |
| Down Payment Refund    | Unearned Revenue & Cash/Bank              |

Accounting reports are generated from posted journal entries to maintain consistency between operational and financial information.

---

## Database & Installation

MauRent uses Supabase PostgreSQL as its primary database.

For a new database installation, refer to:

- `schema.sql` — Initial database structure.
- `supabase/migrations/` — Database migrations.
- `app.js` — Application logic.
- `index.html` — Main application interface.
- `style.css` — Application styling.

**Important Database Notes**

For an existing database, do not rerun the initial schema as a replacement for migrations.

Before applying database updates:

1. Create a database backup.
2. Verify administrator accounts and user roles.
3. Review migration dependencies.
4. Apply migrations sequentially.
5. Reload the Supabase API schema cache when required.
6. Test authentication, database permissions, and accounting transactions.

All required migrations must be successfully applied and tested before using the application for actual business operations.

Refer to the SQL migration files in `supabase/migrations/` for detailed implementation instructions.

---

## Project Objectives

MauRent was developed to demonstrate how an Accounting Information System (AIS) can integrate business operations with financial reporting.

The project focuses on:

- Improving rental business operational efficiency.
- Digitalizing inventory and rental administration.
- Integrating operational transactions with accounting records.
- Improving financial information accuracy.
- Supporting management decision-making through financial data.

---

## Project Information

| Information          | Details                               |
| -------------------- | ------------------------------------- |
| Product Name         | MauRent                               |
| Product Type         | Rental Management & Accounting System |
| Business Focus       | Sound System Rental                   |
| Developer            | Zidan Maulana Hakeem                  |
| Academic Institution | Diponegoro University                 |
| Academic Program     | Accounting                            |
| Project Category     | Accounting Information System         |

---

## Developer

**Zidan Maulana Hakeem**

Accounting Student at Diponegoro University (UNDIP).

Interested in Accounting Information Systems, Business Development, Financial Management, and Digital Business Solutions.

**GitHub:**
[https://github.com/ZidanMaulanaHakeem](https://github.com/ZidanMaulanaHakeem)

---

\<p align="center">   \<strong>MauRent\</strong>\<br>   Smart Rental Management & Accounting System\<br>   \<em>Bridging Business Operations and Financial Intelligence.\</em> \</p>
