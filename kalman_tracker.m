% real time kalman filter tracker
% written by Alvaro Balbin
% goal: tracked colored object and predict its motion using kalman filter

clear; clc; close all;

%% user config
useWebcam = true;
targetColor = "green";
showMask = true; % debug tool to show mask (color segmentation detection)
dt = 1/30; % assuming 30fps

%% setup video source
if useWebcam
    cam = webcam;
else
    disp("sorry no webcam available")
end

%% logging
kalmanInit = false; % set to true when we see our first object

maxFrames = 900; % here we re estimating how many frames we're going to run for
trackedPositions = NaN(maxFrames, 2); % kalman estimate [x, y]
measuredPositions = NaN(maxFrames, 2); % raw detected [x, y]
frameCount = 0;

figure("Name", "Kalman Filter");

%% main loop
while true
    % get frame
    if useWebcam
        frame= snapshot(cam);
    else
        disp("havent figured this one out yet -> prerecorded video ig");
    end
    frameCount = frameCount + 1;

    % detect object in this frame using color segmentation -> c
    [centroid, bbox, mask] = detectObject(frame);
    % disp("lol");
    % disp(centroid);
    % disp("lol"); debugging

    % init kalman filter on first good detection
    if ~kalmanInit && ~isempty(centroid)
        kf = initKalman(dt, centroid);
        kalmanInit = true;
    end

    % if filter is live then do predict 
    if kalmanInit
        % predict step
        kf = kf_predict(kf);
        predictedPosition = kf.x(1:2)'; % transpose from col->row

        % correct if have a successfull detection
        if ~isempty(centroid)
            % z or centroid needs to be a column vector to subtract mathematically
            kf = kf_correct(kf, centroid');
        end
    
        estimatedPosition = kf.x(1:2)'; % you want a row for later
    
        % log data for little analysis
        % after correction the best estimated positon is now
        % we are storing every tracked position we can these analyze later
        trackedPositions(frameCount, :) = estimatedPosition;
        if ~isempty(centroid)
            measuredPositions(frameCount, :) = centroid;
        else
            measuredPositions(frameCount, :) = [NaN, NaN];
        end
    
    
        % draw overlays on frame
        outFrame = frame;
    
        % bbox around detected blob
        if ~isempty(bbox)
            outFrame = insertShape(outFrame, "Rectangle", bbox, ...
                "LineWidth", 3, "Color", "green"); % green is default
        end
            
        % raw measurements from detection
        if ~isempty(centroid)
            outFrame = insertShape(outFrame, "Circle", [centroid 5], ...
                "LineWidth", 3, "Color", "red");
        end
    
        % kalman estimate -> blue circle
        outFrame = insertShape(outFrame, "Circle", [estimatedPosition 5], ...
            "LineWidth", 3, "Color", "blue");
    
        outFrame = insertText(outFrame, [10,10], sprintf("Frame %d", frameCount), ...
            "FontSize", 18, "BoxOpacity", 0.5);
    
        % show results 
        subplot(1, 2, 1);
        imshow(outFrame);
        title("Tracking View");
        drawnow; % see changes immediately on the screen
    
        % debug mask view
        subplot(1,2,2);
        if showMask && ~isempty(mask)
            imshow(mask);
            title("Detection Mask");
        else
            imshow(zeros(size(frame,1),size(frame,2)));
            title("Mask is disabled");
        end
        drawnow;

    else
        % kalman hasnt be started yet
        imshow(frame);
        title("Nothing detected yet");
        drawnow;
    end

    % get an escape feature using keyboard to leave loop
    char = get(gcf, "CurrentCharacter");
    if ~isempty(char) && char == 27
        break;
    end
end

% now trim the size of positions
trackedPositions = trackedPositions(1:frameCount, :);
measuredPositions = measuredPositions(1:frameCount, :);

%% after you run do a little analysis

% compute RMSE values for every valid measurement
measurement = measuredPositions;
estimate = trackedPositions;

truth_idx = ~isnan(measurement(:,1));
error = estimate(truth_idx, :) - measurement(truth_idx, :);
pixelRMSE = sqrt(mean(sum(error.^2, 2)));

fprintf("tracking RMSE = %.2f pixels\n", pixelRMSE)

figure("Name", "Trajectory Comparison")
plot(measurement(:,1), measurement(:, 2), "LineWidth", 3, "DisplayName", ...
    "Measured");
hold on;
plot(estimate(:,1), estimate(:, 2), "LineWidth", 3, "DisplayName", ...
    "Kalman");
set(gca, "YDir", "reverse");
xlabel("x pixels");
ylabel("y pixels");
legend;
title("Object trajectory: raw measurements vs Kalman")

%% color based object detection
% returns to us 
% centroid of the blob in [x, y]
% bbox of blob in [x, y, w, h]
% binary mask of detected color -> above var can also just be []
function [centroid, bbox, mask] = detectObject(frame)
    % turn into hsv frame easier to color manipulate
    hsvFrame = rgb2hsv(frame);
    % fprintf("got hsvFrame\n"); 

    % get components for each part of frame
    hue = hsvFrame(:, :, 1);
    sat = hsvFrame(:, :, 2);
    value = hsvFrame(:, :, 3);
    % fprintf("split channels\n");

    % have these values to tweak ranges for object color
    hueMin = 0.45; hueMax = 0.60; % values from some trial/error
    satMin = 0.2; % make sure its not a shade of gray
    valMin = 0.01; % make sure its not black
    valMax = 0.99;

    % create mask using operators and variables to fit conditon
    mask =  (hue >= hueMin & hue <= hueMax) ...
            & (sat >= satMin) ...
            & (value >= valMin & value <= valMax);
    % fprintf("built mask\n");

    % morphological opening to remove groups of pixels less than x number
    % fancy word :)
    mask = bwareaopen(mask, 180);
    mask = imfill(mask, "holes"); % fill holes inside blob -> due to noise
    % fprintf("cleaned mask\n");
    % get properties on blob
    stats = regionprops(mask, "Area", "Centroid", "BoundingBox");
    % fprintf("ran regionprops\n");

    % case that object is empty
    if isempty(stats)
        centroid = [];
        bbox = [];
        % fprintf("no blobs found\n");
        return;
    end

    % pick largest blob -> most likely to be THE blob
    [~, idx] = max([stats.Area]);
    centroid = stats(idx).Centroid;
    bbox = stats(idx).BoundingBox;
end

%% start kalman filter
% we have for state [x, y, vx, vy]
% raw measurements give us [x, y]
function kf = initKalman(dt, initallocation)
    % needs to know three things:
    % 1. what to track
    % 2. how the track changes / time
    % 3. how you observe it 
    
    kf.F = [ % transition matrix
        1 0 dt 0; % so you tryna get x + vx * dt
        0 1 0 dt; % y + vy * dt
        0 0 1 0;  % vx is 1
        0 0 0 1  % vy is 1
    ];

    kf.H = [ % measurement matrix
        1 0 0 0;
        0 1 0 0
    ];
    
    % covariance of process noise
    q = 1; % how noise do i expect my movement to be -> scalar multiple
    kf.Q = q * [
        (dt^4)/4 0 (dt^3)/2 0;
        0 (dt^4)/4 0 (dt^3)/2;
        (dt^3)/2 0 (dt^2) 0;
        0 (dt^3)/2 0 (dt^2)
    ];
    
    % account for camera noise
    r = 20; % pixel noise you expect
    kf.R =  r * eye(2);
    
    kf.x = [
        initallocation(1);
        initallocation(2);
        0;
        0;
    ];

    kf.P = 100 * eye(4);
end

%% predict step for kalman filter
function kf = kf_predict(kf)
    kf.x = kf.F * kf.x; % predicts next state based on model motion
    kf.P = kf.F * kf.P * kf.F' + kf.Q; % covariance of state
end

%% kalman filter corrector 
function kf = kf_correct(kf, z) % z is what we saw
    S = kf.H * kf.P * kf.H' + kf.R; % uncertainty of predicted measurement
    K = kf.P * kf.H' / S; % kalman gain, how much the trust measurement vs current position
    diff = z - kf.H * kf.x; % where you are vs where you expect to be
    kf.x = kf.x + K * diff; % move prediction towards reality
    I = eye(size(kf.P));
    % more trust => less uncertainty
    kf.P = (I - K * kf.H) * kf.P; % multiply shrink factor affected by K 
end

%% HSV Check
% I have ommitted comments here so you can just copy paste it into the
% Command Window
%{
cam = webcam;
img = snapshot(cam);
figure;
imshow(img);
title("click on your object, then press enter");

[xCoord, yCoord] = ginput(1);

xCoord = round(xCoord);
yCoord = round(yCoord);

rgbPixel = squeeze(frame(xCoord, yCoord, :));
normPixel = double(rgbPixel) / 255;
hsvPixel = rgb2hsv(normPixel');

fpprintf("values for hsv space: Hue=%d, Sat=%d, Val=%d\n", ...
    hsvPixel(1), hsvPixel(2), hsvPixel(3));
%}


