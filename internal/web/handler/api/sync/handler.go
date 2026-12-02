// Package sync exposes the endpoints a device agent (cmd/huginn-sync-mac)
// pushes calendar snapshots to. Like a CalDAV client, the agent lists the
// user's calendars, picks one, and writes into it by ID; it never creates one.
// Authenticated with an app password via Basic Auth, same as CalDAV.
package sync

import (
	"net/http"

	"github.com/labstack/echo/v4"

	"github.com/FyrmForge/huginn/internal/repo"
	"github.com/FyrmForge/huginn/internal/service"
)

type Handler struct {
	caldav   *service.CalDAVService
	calendar *service.CalendarService
	push     *service.PushSyncService
}

func NewHandler(caldav *service.CalDAVService, calendar *service.CalendarService, push *service.PushSyncService) *Handler {
	return &Handler{caldav: caldav, calendar: calendar, push: push}
}

func (h *Handler) RegisterRoutes(e *echo.Echo) {
	e.GET("/api/sync/calendars", h.ListCalendars)
	e.PUT("/api/sync/calendars/:calendarID", h.PutSnapshot)
}

func (h *Handler) auth(c echo.Context) (*repo.User, error) {
	_, pass, ok := c.Request().BasicAuth()
	if !ok {
		c.Response().Header().Set("WWW-Authenticate", `Basic realm="Huginn Sync"`)
		return nil, echo.ErrUnauthorized
	}
	user, err := h.caldav.Authenticate(c.Request().Context(), pass)
	if err != nil {
		return nil, echo.ErrUnauthorized
	}
	return user, nil
}

type calendarInfo struct {
	ID   string `json:"id"`
	Name string `json:"name"`
}

// ListCalendars returns the calendars the user can write synced events into.
func (h *Handler) ListCalendars(c echo.Context) error {
	user, err := h.auth(c)
	if err != nil {
		return c.NoContent(http.StatusUnauthorized)
	}
	cals, err := h.calendar.ListEditableForUser(c.Request().Context(), user.ID)
	if err != nil {
		c.Logger().Errorf("push sync list: %v", err)
		return c.JSON(http.StatusInternalServerError, map[string]string{"error": "list failed"})
	}
	out := make([]calendarInfo, 0, len(cals))
	for _, cal := range cals {
		out = append(out, calendarInfo{ID: cal.ID, Name: cal.Name})
	}
	return c.JSON(http.StatusOK, out)
}

func (h *Handler) PutSnapshot(c echo.Context) error {
	user, err := h.auth(c)
	if err != nil {
		return c.NoContent(http.StatusUnauthorized)
	}
	calID := c.Param("calendarID")
	if !h.calendar.CanEdit(c.Request().Context(), user.ID, calID) {
		return c.JSON(http.StatusForbidden, map[string]string{"error": "calendar not found or not editable"})
	}

	var snap service.Snapshot
	if err := c.Bind(&snap); err != nil {
		return c.JSON(http.StatusBadRequest, map[string]string{"error": "invalid json body"})
	}
	res, err := h.push.ApplySnapshot(c.Request().Context(), user.ID, calID, snap)
	if err != nil {
		c.Logger().Errorf("push sync: %v", err)
		return c.JSON(http.StatusInternalServerError, map[string]string{"error": "sync failed"})
	}
	return c.JSON(http.StatusOK, res)
}
