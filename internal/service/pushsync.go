package service

import (
	"context"
	"fmt"
	"time"

	"github.com/google/uuid"

	"github.com/FyrmForge/huginn/internal/repo"
)

// PushSyncService applies full calendar snapshots pushed by a device agent
// (e.g. cmd/huginn-sync-mac) into an existing huginn calendar. One-way: the
// device is the source of truth for its events, which land as
// imported_readonly; those missing from a snapshot are pruned. Other events in
// the calendar are left alone.
type PushSyncService struct {
	store repo.Store
	event *EventService
}

func NewPushSyncService(store repo.Store, event *EventService) *PushSyncService {
	return &PushSyncService{store: store, event: event}
}

// Snapshot is the wire format for one device calendar.
type Snapshot struct {
	Events []SnapshotEvent `json:"events"`
	// From/To is the window the device read events from. Only events
	// overlapping it are pruned, so history older than the window survives.
	// Zero = unbounded on that side.
	From time.Time `json:"from"`
	To   time.Time `json:"to"`
}

type SnapshotEvent struct {
	UID         string    `json:"uid"`
	Title       string    `json:"title"`
	Description string    `json:"description"`
	Location    string    `json:"location"`
	StartAt     time.Time `json:"start"`
	EndAt       time.Time `json:"end"`
	AllDay      bool      `json:"all_day"`
}

// SyncResult reports what a snapshot changed.
type SyncResult struct {
	CalendarID string `json:"calendar_id"`
	Created    int    `json:"created"`
	Updated    int    `json:"updated"`
	Deleted    int    `json:"deleted"`
	Skipped    int    `json:"skipped"`
}

// ApplySnapshot upserts the snapshot's events by UID into calendarID and
// soft-deletes synced events no longer present in the snapshot. The caller
// checks the user can edit the calendar.
func (s *PushSyncService) ApplySnapshot(ctx context.Context, userID, calendarID string, snap Snapshot) (*SyncResult, error) {
	res := &SyncResult{CalendarID: calendarID}
	now := time.Now()
	keep := make([]string, 0, len(snap.Events))

	for _, in := range snap.Events {
		if in.UID == "" || in.StartAt.IsZero() {
			res.Skipped++
			continue
		}
		end := in.EndAt
		if end.IsZero() {
			end = in.StartAt.Add(time.Hour)
		}
		keep = append(keep, in.UID)

		existing, err := s.store.GetEventByUID(ctx, calendarID, in.UID)
		if err != nil {
			return res, fmt.Errorf("lookup %q: %w", in.UID, err)
		}
		if existing == nil {
			e := &repo.Event{
				ID: uuid.New().String(), CalendarID: calendarID, UID: in.UID,
				Title: in.Title, Description: in.Description, Location: in.Location,
				StartAt: in.StartAt, EndAt: end, Timezone: "UTC", AllDay: in.AllDay,
				Status: "confirmed", Visibility: "private", BusyStatus: "busy",
				ETag: uuid.New().String(), Ownership: "imported_readonly",
				CreatedBy: &userID, UpdatedBy: &userID, CreatedAt: now, UpdatedAt: now,
			}
			if err := s.store.CreateEvent(ctx, e); err != nil {
				return res, fmt.Errorf("create %q: %w", in.UID, err)
			}
			res.Created++
			continue
		}
		if existing.Title == in.Title && existing.Description == in.Description &&
			existing.Location == in.Location && existing.AllDay == in.AllDay &&
			existing.StartAt.Equal(in.StartAt) && existing.EndAt.Equal(end) {
			continue // unchanged
		}
		existing.Title, existing.Description, existing.Location = in.Title, in.Description, in.Location
		existing.StartAt, existing.EndAt, existing.AllDay = in.StartAt, end, in.AllDay
		existing.ETag = uuid.New().String()
		existing.UpdatedBy = &userID
		if err := s.store.UpdateEvent(ctx, existing); err != nil {
			return res, fmt.Errorf("update %q: %w", in.UID, err)
		}
		res.Updated++
	}

	deleted, err := s.store.DeleteEventsNotIn(ctx, calendarID, keep, snap.From, snap.To)
	if err != nil {
		return res, fmt.Errorf("prune: %w", err)
	}
	res.Deleted = deleted

	if res.Created+res.Updated+res.Deleted > 0 {
		s.event.NotifyCalendar(ctx, calendarID)
	}
	return res, nil
}
