% =========================================================================
% Sustainable Flowshop Scheduling with Shared I/O and Variable Batching
% Industrial Systems Optimization - Assignment 2
% Author: Federico Gossetti
% =========================================================================
% TASK 1: Database Connection, Data Extraction, and Output Formatting
% =========================================================================
% 1. Connect to the MySQL database.
%    Credentials and the JDBC driver path live in db_config.m, which is not
%    tracked by git. Copy db_config_template.m to db_config.m and fill it in.
cfg = db_config();
javaaddpath(cfg.jdbcDriver);
% Use the native connection syntax
conn = database(cfg.dbName, cfg.username, cfg.password, ...
    'Vendor', cfg.vendor, 'Server', cfg.server, 'PortNumber', cfg.port);
% 2. Query Data from the Relational Database
disp('Fetching Orders...');
queryOrders = 'SELECT * FROM Orders INNER JOIN FamilyGroups ON Orders.FamilyID = FamilyGroups.FamilyID';
ordersData = fetch(conn, queryOrders);
disp(ordersData);
disp('Fetching Machine Setup Cost Matrix...');
querySetup = 'SELECT * FROM SetupCostMatrix';
setupMatrix = fetch(conn, querySetup);
disp(setupMatrix);
% Close the database connection
close(conn);
% =========================================================================
% TASK 2: MILP Formalization for Flowshop with Variable Batching
% =========================================================================
% --- 1. Dynamic Data Initialization (From Task 1 Database Fetch) ---
disp('Parsing data dynamically from the database fetch...');
M_stages = 5; % M1-In, M2, M3, M4, M1-Out
Weight = 5.0; % Objective Weight balancing Energy and Tardiness
BigM = 10000;
% Extract N (Number of jobs)
N = height(ordersData); 
% Extract Processing Times (P)
P = double([ordersData.Proc_M1_In, ordersData.Proc_M2, ordersData.Proc_M3, ...
     ordersData.Proc_M4, ordersData.Proc_M1_Out]);
% Extract Due Dates
DueDates = double(ordersData.DueDate);
% Convert String Family IDs to Numerical IDs (1 for FA, 2 for FB)
Family = zeros(N, 1);
Family(strcmp(ordersData.FamilyID, 'FA')) = 1;
Family(strcmp(ordersData.FamilyID, 'FB')) = 2;
NumFamilies = length(unique(Family));
% Extract Machine Setup Data
% Assuming setupMatrix is sorted M1, M2, M3, M4
SetupTime = double([setupMatrix.SetupTime_min; 0]');   % Add 0 for M1-Out
SetupEnergy = double([setupMatrix.SetupEnergy_kWh; 0]'); 
MaxBatch = double([setupMatrix.MaxBatch_units; 1]');   % Add 1 for M1-Out
disp('Data parsed successfully! Starting MILP...');
% --- 2. Create Optimization Problem ---
prob = optimproblem('ObjectiveSense', 'minimize');
% --- 3. Decision Variables ---
% x(j,k): 1 if job j is assigned to sequence position k
x = optimvar('x', N, N, 'Type', 'integer', 'LowerBound', 0, 'UpperBound', 1);
% z(k,m): 1 if position k triggers a setup on stage m
z = optimvar('z', N, M_stages, 'Type', 'integer', 'LowerBound', 0, 'UpperBound', 1);
% S(k,m) & C(k,m): Start and Completion times for position k at stage m
S = optimvar('S', N, M_stages, 'LowerBound', 0);
C = optimvar('C', N, M_stages, 'LowerBound', 0);
% T(k): Tardiness of the job in position k
T = optimvar('T', N, 'LowerBound', 0);
% Binary variable for M1 bottleneck sharing (M1-In vs M1-Out)
% y_overlap(k, q) = 1 if M1-Out of pos k precedes M1-In of pos q
y_overlap = optimvar('y_overlap', N, N, 'Type', 'integer', 'LowerBound', 0, 'UpperBound', 1);
% --- 4. Constraints ---
% C1: Assignment Constraints
prob.Constraints.AssignJob = sum(x, 2) == 1;
prob.Constraints.AssignPos = sum(x, 1) == 1;
% C2: Completion Time Calculation
for k = 1:N
    for m = 1:M_stages
        % C = S + (processing time of whichever job is assigned to position k)
        prob.Constraints.(sprintf('CompTime_%d_%d', k, m)) = ...
            C(k,m) == S(k,m) + sum(x(:,k) .* P(:,m));
    end
end
% C3: Flowshop Precedence (Job moves stage to stage)
for k = 1:N
    for m = 1:(M_stages-1)
        prob.Constraints.(sprintf('Flow_%d_%d', k, m)) = S(k,m+1) >= C(k,m);
    end
end
% C4: Machine Sequence & Setup Triggers
% Position 1 always triggers a setup on M2, M3, M4
for m = 2:4
    prob.Constraints.(sprintf('FirstSetup_M%d', m)) = z(1,m) == 1;
end

% FIX: position 1 must wait for setup to finish
for m = 2:4
    prob.Constraints.(sprintf('FirstPos_Setup_%d', m)) = ...
        S(1,m) >= SetupTime(m) * z(1,m);
end

for k = 2:N
    for m = 1:M_stages
        % Machine can only process one job at a time
        prob.Constraints.(sprintf('MachSeq_%d_%d', k, m)) = ...
            S(k,m) >= C(k-1,m) + SetupTime(m) * z(k,m);
    end
    % Setup Logic for M2, M3, M4 (Variable Batching)
    for m = 2:4
        for f = 1:NumFamilies
            fam_k = sum(x(Family == f, k));
            fam_prev = sum(x(Family == f, k-1));
            prob.Constraints.(sprintf('SetupTrig_%d_%d_F%d', k, m, f)) = ...
                z(k,m) >= fam_k - fam_prev;
        end
    end
end
% C5: Max Batch Limits
for m = 2:4
    for k = 1:(N - MaxBatch(m))
        % Must have at least one setup within any window of size (MaxBatch + 1)
        prob.Constraints.(sprintf('MaxBatch_%d_%d', m, k)) = ...
            sum(z(k:k+MaxBatch(m), m)) >= 1;
    end
end
% C6: Bottleneck Sharing M1 (M1-In cannot overlap with M1-Out)
for k = 1:N
    for q = 1:N
        if k ~= q
            % Either k's Out happens before q's In, OR q's In happens before k's Out
            prob.Constraints.(sprintf('M1Overlap1_%d_%d', k, q)) = ...
                S(q,1) >= C(k,5) - BigM * (1 - y_overlap(k,q));
            prob.Constraints.(sprintf('M1Overlap2_%d_%d', k, q)) = ...
                S(k,5) >= C(q,1) - BigM * y_overlap(k,q);
        end
    end
end
% C7: Tardiness Calculation
for k = 1:N
    prob.Constraints.(sprintf('Tardiness_%d', k)) = ...
        T(k) >= C(k,5) - sum(x(:,k) .* DueDates);
end
% --- 5. Objective Function ---
TotalTardiness = sum(T);
TotalEnergy = sum(SetupEnergy(2) * z(:,2)) + sum(SetupEnergy(3) * z(:,3)) + sum(SetupEnergy(4) * z(:,4));
prob.Objective = TotalTardiness + Weight * TotalEnergy;
% --- 6. Solve and Extract Results ---
options = optimoptions('intlinprog', 'Display', 'off');
[sol, fval, exitflag] = solve(prob, 'Options', options);
if exitflag > 0
    disp('Optimal MILP Schedule Found!');
    % Objective Breakdown (Clearly showing achievement of objective)
    opt_tardiness = evaluate(TotalTardiness, sol);
    opt_energy = evaluate(TotalEnergy, sol);
    fprintf('--- Objective Function Breakdown ---\n');
    fprintf('Total Tardiness Penalty: %.2f mins\n', opt_tardiness);
    fprintf('Total Setup Energy:      %.2f kWh\n', opt_energy);
    fprintf('Weighted Objective Val:  %.2f\n', fval);
    % Extract Sequence
    disp('--- Optimal Job Sequence ---');
    sequence_idx = zeros(N,1);
    for k = 1:N
        sequence_idx(k) = find(round(sol.x(:,k)) == 1);
        fprintf('Position %d: Job %d (Due: %d)\n', k, sequence_idx(k), DueDates(sequence_idx(k)));
    end
else
    disp('No optimal solution found.');
end
% =========================================================================
% BRIDGE: Extracting MILP Solution to Dynamic Schedule Matrix
% =========================================================================
% Initialize an empty schedule array
dynamic_schedule = [];
% Extract the optimal sequence of jobs
% sol.x is a binary matrix where rows are jobs (j) and columns are positions (k)
optimal_jobs = zeros(N, 1);
for k = 1:N
    optimal_jobs(k) = find(round(sol.x(:,k)) == 1);
end
% Reconstruct the Schedule
for k = 1:N
    job_id = optimal_jobs(k);
    fam_id = Family(job_id);
    % --- 1. M1-In (Stage 1) ---
    start_t = evaluate(S(k,1), sol);
    dur = P(job_id, 1);
    dynamic_schedule = [dynamic_schedule; job_id, 1, start_t, dur, fam_id, 3];
    % --- 2. M2, M3, M4 (Stages 2, 3, 4) ---
    for m = 2:4
        % Check if a setup was triggered at this position for this machine
        is_setup = round(evaluate(z(k,m), sol));
        if is_setup == 1
            % Calculate setup start time (Completion of previous pos + gap, or just before this job starts)
            setup_start = max(0,evaluate(S(k,m), sol) - SetupTime(m));
            % Add Setup Block (JobID = 0, Family = 0, TaskType = 2)
            dynamic_schedule = [dynamic_schedule; 0, m, setup_start, SetupTime(m), 0, 2];
        end
        % Add Processing Block
        start_t = evaluate(S(k,m), sol);
        dur = P(job_id, m);
        dynamic_schedule = [dynamic_schedule; job_id, m, start_t, dur, fam_id, 1];
    end
    % --- 3. M1-Out (Stage 5) ---
    start_t = evaluate(S(k,5), sol);
    dur = P(job_id, 5);
    dynamic_schedule = [dynamic_schedule; job_id, 1, start_t, dur, fam_id, 4];
end
% Display the dynamic schedule
disp('--- Dynamically Generated Schedule Matrix ---');
disp(dynamic_schedule);
% =========================================================================
% TASK 1 (continued): Build optimized_schedule dynamically from MILP solution
% =========================================================================
optimized_schedule = table();
machine_names = {'M2', 'M3', 'M4'};
machine_indices = [2, 3, 4];

rows_machine = {};
rows_batchid = [];
rows_family = {};
rows_jobs = {};
rows_energy = [];

for m_idx = 1:3
    m = machine_indices(m_idx);
    batch_id = 0;
    current_batch = {};
    current_fam = -1;

    for k = 1:N
        job_id = sequence_idx(k);
        fam_id = Family(job_id);
        fam_name = ordersData.FamilyName{job_id};
        job_name = ordersData.OrderID{job_id};
        is_setup = round(sol.z(k, m));

        if is_setup == 1
            % Save previous batch if exists
            if ~isempty(current_batch)
                rows_machine{end+1} = machine_names{m_idx};
                rows_batchid(end+1) = batch_id;
                rows_family{end+1} = ordersData.FamilyName{sequence_idx(find(round(sol.z(:,m)),1))};
                rows_jobs{end+1} = strjoin(current_batch, ', ');
                rows_energy(end+1) = SetupEnergy(m);
            end
            % Start new batch
            batch_id = batch_id + 1;
            current_batch = {job_name};
            current_fam = fam_id;
        else
            current_batch{end+1} = job_name;
        end
    end

    % Save last batch
    if ~isempty(current_batch)
        rows_machine{end+1} = machine_names{m_idx};
        rows_batchid(end+1) = batch_id;
        rows_family{end+1} = fam_name;
        rows_jobs{end+1} = strjoin(current_batch, ', ');
        rows_energy(end+1) = SetupEnergy(m);
    end
end

optimized_schedule.Machine = rows_machine';
optimized_schedule.BatchID = rows_batchid';
optimized_schedule.Family = rows_family';
optimized_schedule.Batched_Jobs = rows_jobs';
optimized_schedule.Total_Setup_Energy_kWh = rows_energy';

disp('--- Exported Batching Strategy (from MILP solution) ---');
disp(optimized_schedule);
writetable(optimized_schedule, 'Optimized_Batch_Sequence.csv');
disp('Sequence exported to Optimized_Batch_Sequence.csv');
% =========================================================================
% TASK 3: Batch-Earliest-Due-Date (BEDD) Heuristic vs MILP Comparison
% =========================================================================
% --- Parameters ---
N_values = [10, 20, 40]; % Problem sizes to compare
TimeWindow = 30;         % Delta t for grouping batches
TimeLimit_Sec = 120;     % Max allowed time for MILP solver for large N

% Initialize results table
results = table('Size', [3, 5], ...
    'VariableTypes', {'double', 'double', 'double', 'double', 'double'}, ...
    'VariableNames', {'N_Jobs', 'MILP_Obj', 'MILP_Time_s', 'BEDD_Obj', 'BEDD_Time_s'});
fprintf('Starting Comparison Study...\n');
fprintf('------------------------------------------------------------\n');
for i = 1:length(N_values)
    N_test = N_values(i);
    fprintf('\nGenerating and solving instance for N = %d jobs...\n', N_test);
    % 1. Generate Random Instance (based on Table 1 properties)
    % Random processing times between 10 and 25
    P_test = randi([10, 25], N_test, 5); 
    % Random Due Dates scaled by N to create realistic tightness
    DueDates_test = randi([50, 50 * N_test], N_test, 1); 
    % Random Families (1 or 2)
    Family_test = randi([1, 2], N_test, 1); 
    
    % 2. Run BEDD Heuristic
    tic;
    [bedd_seq, bedd_energy, bedd_tardiness] = runBEDD(P_test, DueDates_test, Family_test, TimeWindow, MaxBatch, SetupEnergy, SetupTime);
    bedd_time = toc;
    bedd_obj = bedd_tardiness + Weight * bedd_energy;
    fprintf('BEDD Heuristic solved in %.3f seconds. Obj: %.2f\n', bedd_time, bedd_obj);
    
    % 3. Run ACTUAL MILP formulation
    fprintf('Running MILP Solver (Max Time Allowed: %d sec). This may take a while...\n', TimeLimit_Sec);
    [milp_obj, milp_time] = solveMILP_Limited(P_test, DueDates_test, Family_test, SetupEnergy, MaxBatch, Weight, TimeLimit_Sec); 
    
    if isinf(milp_obj)
        fprintf('  -> MILP timed out and did not find a feasible integer solution.\n');
    else
        fprintf('MILP solver finished in %.2f seconds. Obj: %.2f\n', milp_time, milp_obj);
    end
    
    % 4. Store Results
    results(i,:) = {N_test, milp_obj, milp_time, bedd_obj, bedd_time};
end
disp('--- Comparison Summary ---');
disp(results);

% =========================================================================
% TASK 4: Gantt Chart Visualization with M1 Bottleneck Interleaving
% =========================================================================
% --- 2. Setup Figure and Colors ---
figure('Name', 'Flowshop Gantt Chart', 'Position', [100, 100, 1000, 500], 'Color', 'w');
hold on;
% Define distinct colors for device families
color_FamA = [0.2, 0.6, 0.8]; % Light Blue
color_FamB = [0.9, 0.5, 0.1]; % Orange
color_Setup = [0.7, 0.7, 0.7]; % Gray
machine_labels = {'M1 (In/Out Shared)', 'M2 (Decapping)', 'M3 (Cleaning)', 'M4 (Soldering)'};
y_offsets = [4, 3, 2, 1]; % Reverse order so M1 is at the top
bar_height = 0.6;
% --- 3. Draw the Gantt Blocks ---
for i = 1:size(dynamic_schedule, 1)
    job = dynamic_schedule(i, 1);
    mach = dynamic_schedule(i, 2);
    start_t = dynamic_schedule(i, 3);
    dur = dynamic_schedule(i, 4);
    fam = dynamic_schedule(i, 5);
    task_type = dynamic_schedule(i, 6);
    y_pos = y_offsets(mach) - bar_height/2;
    % Determine Color
    if task_type == 2
        block_color = color_Setup;
        label_text = 'Setup';
    elseif fam == 1
        block_color = color_FamA;
        if task_type == 3, label_text = sprintf('J%d-In', job);
        elseif task_type == 4, label_text = sprintf('J%d-Out', job);
        else, label_text = sprintf('J%d', job); end
    else
        block_color = color_FamB;
        if task_type == 3, label_text = sprintf('J%d-In', job);
        elseif task_type == 4, label_text = sprintf('J%d-Out', job);
        else, label_text = sprintf('J%d', job); end
    end
    % Draw Rectangle
    rectangle('Position', [start_t, y_pos, dur, bar_height], ...
        'FaceColor', block_color, 'EdgeColor', 'k', 'LineWidth', 1);
    % Add Text Label inside block
    text(start_t + dur/2, y_offsets(mach), label_text, ...
        'HorizontalAlignment', 'center', 'VerticalAlignment', 'middle', ...
        'FontSize', 8, 'FontWeight', 'bold', 'Color', 'k');
end
% --- 4. Formatting and Annotations ---
% Axes settings
yticks(1:4);
yticklabels(flip(machine_labels));
xlabel('Time (minutes)', 'FontWeight', 'bold');
title('Flowshop Schedule: M1 Bottleneck & Variable Batching', 'FontWeight', 'bold', 'FontSize', 14);
grid on;
ax = gca;
ax.GridLineStyle = ':';
ax.Layer = 'top';
ylim([0.5 4.8]);
xlim([0, max(dynamic_schedule(:,3) + dynamic_schedule(:,4)) + 10]);
% Custom Legend
h1 = patch([0 0 0 0], [0 0 0 0], color_FamA, 'EdgeColor', 'k');
h2 = patch([0 0 0 0], [0 0 0 0], color_FamB, 'EdgeColor', 'k');
h3 = patch([0 0 0 0], [0 0 0 0], color_Setup, 'EdgeColor', 'k');
legend([h1, h2, h3], {'Brand A (Family 1)', 'Brand B (Family 2)', 'Machine Setup'}, ...
    'Location', 'northeast', 'Orientation', 'horizontal');
hold off;

% =========================================================================
% LOCAL FUNCTIONS
% =========================================================================
function [sequence, total_energy, total_tardiness] = runBEDD(P, DueDates, Family, TimeWindow, MaxBatch, SetupEnergy, SetupTime)
    % BEDD Heuristic Implementation
    N = length(DueDates);
    % 1. Sort by Earliest Due Date
    [sorted_DD, sorted_idx] = sort(DueDates);
    sorted_Family = Family(sorted_idx);
    sequence = [];
    skip_idx = false(N, 1);
    % 2. Group into Batches
    for j = 1:N
        if skip_idx(j)
            continue;
        end
        current_job = sorted_idx(j);
        current_fam = sorted_Family(j);
        current_dd = sorted_DD(j);
        % Start a new batch
        batch = current_job;
        skip_idx(j) = true;
        % Look ahead for jobs of the SAME family within the TIME WINDOW
        for k = (j+1):N
            if ~skip_idx(k)
                % Check Family match and Time Window constraint
                if sorted_Family(k) == current_fam && sorted_DD(k) <= (current_dd + TimeWindow)
                    % Check max batch constraints
                    if length(batch) < min(MaxBatch(2:4))
                        batch = [batch, sorted_idx(k)];
                        skip_idx(k) = true;
                    end
                end
            end
        end
        % Append formed batch to final sequence
        sequence = [sequence, batch];
    end
% 3. Flowshop Evaluation - Real flowshop simulation
total_energy = 0;
prev_fam = -1;
completion_times = zeros(1, N); % Real completion time for each job

% End times on each machine (to calculate waiting times)
machine_free = zeros(1, 5); % When each machine becomes available

for s = 1:N
    job_idx = sequence(s);
    fam = Family(job_idx);
    
    % Calculate setup energy for family change
    if fam ~= prev_fam
        total_energy = total_energy + sum(SetupEnergy(2:4));
        setup_extra = SetupTime(2:4); % setup times for M2, M3, M4
        prev_fam = fam;
    else
        setup_extra = zeros(1, 3);
    end
    
    % Simulate the job through 5 stages
    start_t = zeros(1, 5);
    
    % M1-In (stage 1)
    start_t(1) = machine_free(1);
    machine_free(1) = start_t(1) + P(job_idx, 1);
    
    % M2, M3, M4 (stage 2,3,4)
    for m = 2:4
        start_t(m) = max(machine_free(m), machine_free(m-1)) + setup_extra(m-1);
        machine_free(m) = start_t(m) + P(job_idx, m);
    end
    
    % M1-Out (stage 5) - must wait for M4 and M1 to be free
    start_t(5) = max(machine_free(1), machine_free(4));
    machine_free(1) = start_t(5) + P(job_idx, 5);
    
    completion_times(s) = machine_free(1); % end M1-Out
end

% Calculate actual tardiness
tardiness_array = max(0, completion_times - DueDates(sequence')');
total_tardiness = sum(tardiness_array);
end
% --- ACTUAL MILP SOLVER FOR TASK 3 LOOP ---
function [obj, cpu_time] = solveMILP_Limited(P, DueDates, Family, SetupEnergy, MaxBatch, Weight, TimeLimit)
    N = length(DueDates);
    M_stages = 5;
    SetupTime = [0, 15, 30, 20, 0]; % From Table 2
    BigM = 10000;
    NumFamilies = length(unique(Family));
    
    prob = optimproblem('ObjectiveSense', 'minimize');
    
    x = optimvar('x', N, N, 'Type', 'integer', 'LowerBound', 0, 'UpperBound', 1);
    z = optimvar('z', N, M_stages, 'Type', 'integer', 'LowerBound', 0, 'UpperBound', 1);
    S = optimvar('S', N, M_stages, 'LowerBound', 0);
    C = optimvar('C', N, M_stages, 'LowerBound', 0);
    T = optimvar('T', N, 'LowerBound', 0);
    y_overlap = optimvar('y_overlap', N, N, 'Type', 'integer', 'LowerBound', 0, 'UpperBound', 1);
    
    prob.Constraints.AssignJob = sum(x, 2) == 1;
    prob.Constraints.AssignPos = sum(x, 1) == 1;
    
    for k = 1:N
        for m = 1:M_stages
            prob.Constraints.(sprintf('CompTime_%d_%d', k, m)) = C(k,m) == S(k,m) + sum(x(:,k) .* P(:,m));
        end
    end
    for k = 1:N
        for m = 1:(M_stages-1)
            prob.Constraints.(sprintf('Flow_%d_%d', k, m)) = S(k,m+1) >= C(k,m);
        end
    end
    for m = 2:4
        prob.Constraints.(sprintf('FirstSetup_M%d', m)) = z(1,m) == 1;
    end
    for k = 2:N
        for m = 1:M_stages
            prob.Constraints.(sprintf('MachSeq_%d_%d', k, m)) = S(k,m) >= C(k-1,m) + SetupTime(m) * z(k,m);
        end
        for m = 2:4
            for f = 1:NumFamilies
                fam_k = sum(x(Family == f, k));
                fam_prev = sum(x(Family == f, k-1));
                prob.Constraints.(sprintf('SetupTrig_%d_%d_F%d', k, m, f)) = z(k,m) >= fam_k - fam_prev;
            end
        end
    end
    for m = 2:4
        for k = 1:(N - MaxBatch(m))
            prob.Constraints.(sprintf('MaxBatch_%d_%d', m, k)) = sum(z(k:k+MaxBatch(m), m)) >= 1;
        end
    end
    for k = 1:N
        for q = 1:N
            if k ~= q
                prob.Constraints.(sprintf('M1Overlap1_%d_%d', k, q)) = S(q,1) >= C(k,5) - BigM * (1 - y_overlap(k,q));
                prob.Constraints.(sprintf('M1Overlap2_%d_%d', k, q)) = S(k,5) >= C(q,1) - BigM * y_overlap(k,q);
            end
        end
    end
    for k = 1:N
        prob.Constraints.(sprintf('Tardiness_%d', k)) = T(k) >= C(k,5) - sum(x(:,k) .* DueDates);
    end
    
    TotalTardiness = sum(T);
    TotalEnergy = sum(SetupEnergy(2) * z(:,2)) + sum(SetupEnergy(3) * z(:,3)) + sum(SetupEnergy(4) * z(:,4));
    prob.Objective = TotalTardiness + Weight * TotalEnergy;
    
    % Use MaxTime to prevent freezing on large N
    options = optimoptions('intlinprog', 'Display', 'off', 'MaxTime', TimeLimit);
    
    tic;
    [~, fval, exitflag] = solve(prob, 'Options', options);
    cpu_time = toc;
    
    % Handle cases where it times out without finding an integer solution
    if exitflag > 0 || (exitflag == 0 && ~isempty(fval) && ~isnan(fval))
        obj = fval;
    else
        obj = Inf; % Timed out without an incumbent solution
    end
end